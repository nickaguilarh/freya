import Foundation

/// Adapter: talks to a Streamable HTTP MCP server. Each message is a POST; the answer is either
/// `application/json` or a `text/event-stream` from which the first event with the matching id is used.
/// Headers come from the server secret (`bearer` becomes `Authorization: Bearer ...`).
final class MCPHTTPClientTransport: MCPClientTransport, @unchecked Sendable {
    private static let maxBody = 10 * 1024 * 1024

    private let endpoint: String
    private let headers: [String: String]
    /// OAuth: returns the access token to send (`true` = refresh first). nil = not signed in, use `headers`.
    private let tokenProvider: (@Sendable (_ forceRefresh: Bool) async throws -> String?)?
    private let session: URLSession
    private let timeout: TimeInterval
    private let lock = NSLock()
    private var sessionID: String?
    private var closed = false

    init(url: String, headers: [String: String], timeout: TimeInterval = 30, session: URLSession = .shared,
         tokenProvider: (@Sendable (_ forceRefresh: Bool) async throws -> String?)? = nil) {
        self.tokenProvider = tokenProvider
        self.endpoint = url.trimmingCharacters(in: .whitespacesAndNewlines)
        self.headers = headers
        self.timeout = timeout
        self.session = session
    }

    /// https anywhere; plain http only for local servers (same rule as `OpenAIWire.validate`).
    static func validate(_ text: String) throws -> URL {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty else {
            throw MCPTransportError.invalidURL
        }
        switch scheme {
        case "https": return url
        case "http":
            let local = host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".local")
            if !local { throw MCPTransportError.insecureURL }
            return url
        default: throw MCPTransportError.invalidURL
        }
    }

    func send(_ request: Data) async throws -> Data? {
        let url = try Self.validate(endpoint)
        if lock.withLock({ closed }) { throw MCPTransportError.closed("closed") }
        let key = MCPClientWire.idKey(of: request)

        var urlRequest = URLRequest(url: url, timeoutInterval: timeout)
        urlRequest.httpMethod = "POST"
        urlRequest.httpBody = request
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        var oauthToken = try await tokenProvider?(false)
        applyHeaders(to: &urlRequest, oauthToken: oauthToken)

        var (bytes, response) = try await perform(urlRequest)
        guard var http = response as? HTTPURLResponse else { throw MCPTransportError.badResponse("not HTTP") }
        if http.statusCode == 401, let tokenProvider {
            // The token may have been revoked or expired early: refresh once and retry.
            if let fresh = try? await tokenProvider(true), fresh != oauthToken {
                oauthToken = fresh
                applyHeaders(to: &urlRequest, oauthToken: fresh)
                (bytes, response) = try await perform(urlRequest)
                guard let retried = response as? HTTPURLResponse else { throw MCPTransportError.badResponse("not HTTP") }
                http = retried
            }
        }
        if http.statusCode == 401 {
            throw MCPTransportError.unauthorized(http.value(forHTTPHeaderField: "WWW-Authenticate") ?? "")
        }
        if let id = http.value(forHTTPHeaderField: "Mcp-Session-Id") { lock.withLock { sessionID = id } }

        guard (200..<300).contains(http.statusCode) else {
            let body = (try? await readAll(bytes)) ?? Data()
            if http.statusCode == 404, lock.withLock({ sessionID }) != nil {
                lock.withLock { sessionID = nil }
                throw MCPTransportError.closed("the session expired")
            }
            throw MCPTransportError.http(http.statusCode, String(decoding: body.prefix(200), as: UTF8.self))
        }
        guard let key else {
            for try await _ in bytes {} // drain a notification's answer (usually 202, empty)
            return nil
        }
        let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        if contentType.contains("text/event-stream") {
            return try await firstEvent(in: bytes, matching: key)
        }
        let body = try await readAll(bytes)
        return try Self.select(from: body, key: key)
    }

    func close() {
        let id: String? = lock.withLock {
            closed = true
            defer { sessionID = nil }
            return sessionID
        }
        guard let id, let url = try? Self.validate(endpoint) else { return }
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.httpMethod = "DELETE"
        request.setValue(id, forHTTPHeaderField: "Mcp-Session-Id")
        applyHeaders(to: &request, oauthToken: nil)
        session.dataTask(with: request).resume() // best effort; servers may answer 405
    }

    // MARK: Private

    private func applyHeaders(to request: inout URLRequest, oauthToken: String?) {
        for (name, value) in headers {
            if oauthToken != nil, name.lowercased() == "bearer" || name.lowercased() == "authorization" { continue }
            if name.lowercased() == "bearer" {
                request.setValue("Bearer \(value)", forHTTPHeaderField: "Authorization")
            } else {
                request.setValue(value, forHTTPHeaderField: name)
            }
        }
        if let oauthToken { request.setValue("Bearer \(oauthToken)", forHTTPHeaderField: "Authorization") }
        if let id = lock.withLock({ sessionID }) { request.setValue(id, forHTTPHeaderField: "Mcp-Session-Id") }
    }

    private func perform(_ request: URLRequest) async throws -> (URLSession.AsyncBytes, URLResponse) {
        do {
            return try await session.bytes(for: request)
        } catch let error as URLError where error.code == .timedOut {
            throw MCPTransportError.timeout
        }
    }

    private func readAll(_ bytes: URLSession.AsyncBytes) async throws -> Data {
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > Self.maxBody { throw MCPTransportError.badResponse("response too large") }
        }
        return data
    }

    private func firstEvent(in bytes: URLSession.AsyncBytes, matching key: String) async throws -> Data {
        var dataLines: [String] = []
        for try await line in bytes.lines {
            if line.isEmpty {
                if let found = Self.matching(dataLines.joined(separator: "\n"), key: key) { return found }
                dataLines = []
            } else if line.hasPrefix("data:") {
                dataLines.append(String(line.dropFirst(5)).trimmingCharacters(in: .init(charactersIn: " ")))
            }
        }
        if let found = Self.matching(dataLines.joined(separator: "\n"), key: key) { return found }
        throw MCPTransportError.badResponse("the event stream ended without an answer")
    }

    /// A JSON body may be one message or a batch; picks the one answering `key`.
    static func select(from body: Data, key: String) throws -> Data {
        if let found = matching(String(decoding: body, as: UTF8.self), key: key) { return found }
        throw MCPTransportError.badResponse("no answer for the request")
    }

    private static func matching(_ text: String, key: String) -> Data? {
        let data = Data(text.utf8)
        guard let parsed = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let items = (parsed as? [Any]) ?? [parsed]
        for case let item as [String: Any] in items where item["method"] == nil && MCPClientWire.idKey(item["id"]) == key {
            return try? JSONSerialization.data(withJSONObject: item)
        }
        return nil
    }
}
