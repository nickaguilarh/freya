import AppKit
import CryptoKit
import Foundation
import Network

/// Adapter: OAuth 2.1 sign-in for HTTP MCP servers (discovery, PKCE, loopback redirect, refresh).
/// The browser opens only from `signIn`. Endpoints found in server metadata are untrusted: every one must be
/// https (or localhost http). Tokens are stored in the Keychain through `KeyedSecretStore`, key `<id>.oauth`.
@MainActor
final class MCPOAuthManager: MCPOAuthAuthorizing {
    private let secrets: any KeyedSecretStore
    private let session: URLSession
    private let openURL: (URL) -> Void
    private let now: () -> Date
    /// Single flight: parallel tool calls share one refresh (refresh tokens may rotate).
    private var refreshing: [UUID: Task<OAuthTokenSet?, Error>] = [:]

    init(secrets: any KeyedSecretStore, session: URLSession = .shared,
         openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }, now: @escaping () -> Date = Date.init) {
        self.secrets = secrets
        self.session = session
        self.openURL = openURL
        self.now = now
    }

    // MARK: Port

    func isSignedIn(serverID: UUID) -> Bool { stored(serverID) != nil }

    func signOut(serverID: UUID) {
        refreshing[serverID]?.cancel()
        refreshing[serverID] = nil
        secrets.removeSecret(for: Self.key(serverID))
    }

    func accessToken(serverID: UUID, forceRefresh: Bool) async throws -> String? {
        guard let tokens = stored(serverID) else { return nil }
        guard forceRefresh || tokens.needsRefresh(now: now()) else { return tokens.accessToken }
        return try await refreshed(serverID, from: tokens)?.accessToken
    }

    func signIn(serverID: UUID, url: String, client preset: MCPServerConfig.OAuthClient?) async throws {
        guard MCPOAuthWire.isAllowedEndpoint(url), let serverURL = URL(string: url),
              MCPOAuthWire.canonicalResource(url) != nil else { throw MCPTransportError.invalidURL }

        let challenge = try await probe(serverURL)
        let found = try await authorizationServer(for: serverURL, challenge: challenge)
        let metadata = try await serverMetadata(issuer: found.issuer)
        let resource = MCPOAuthWire.resourceIdentifier(declared: found.resource, serverURL: url) ?? url
        let scope = MCPOAuthWire.scope(challenge: challenge.scope, resource: found.scopes, server: metadata.scopesSupported)

        let receiver = LoopbackReceiver()
        let fixedPort = preset?.callbackPort.flatMap { (1...65535).contains($0) ? UInt16($0) : nil }
        let port: UInt16
        do {
            port = try await receiver.start(port: fixedPort)
        } catch where fixedPort != nil {
            throw MCPOAuthError.portInUse(Int(fixedPort ?? 0))
        }
        defer { receiver.stop() }
        // A pre-registered client uses the redirect the user registered (`localhost`, like other MCP clients).
        let redirect = "http://\(preset == nil ? "127.0.0.1" : "localhost"):\(port)/callback"

        let client: (id: String, secret: String?)
        if let preset, !preset.clientID.trimmingCharacters(in: .whitespaces).isEmpty {
            client = (preset.clientID.trimmingCharacters(in: .whitespaces), secrets.secret(for: MCPOAuthWire.clientSecretKey(serverID)))
        } else {
            client = try await register(with: metadata, redirect: redirect)
        }
        let verifier = Self.randomToken(bytes: 32)
        let state = Self.randomToken(bytes: 16)
        let codeChallenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        guard let authURL = MCPOAuthWire.authorizationURL(endpoint: metadata.authorizationEndpoint, clientID: client.id,
                                                          redirectURI: redirect, state: state, challenge: codeChallenge,
                                                          scope: scope, resource: resource) else {
            throw MCPOAuthError.metadataNotFound
        }
        openURL(authURL)

        let answer = try await receiver.callback(timeout: 180)
        if let error = answer["error"] { throw MCPOAuthError.denied(answer["error_description"] ?? error) }
        guard answer["state"] == state else { throw MCPOAuthError.stateMismatch }
        if let iss = answer["iss"] {
            guard iss == metadata.issuer else { throw MCPOAuthError.issuerMismatch }
        } else if metadata.issuerParameterSupported == true {
            throw MCPOAuthError.issuerMismatch
        }
        guard let code = answer["code"], !code.isEmpty else { throw MCPOAuthError.denied("no authorization code") }

        var form = [("grant_type", "authorization_code"), ("code", code), ("redirect_uri", redirect),
                    ("client_id", client.id), ("code_verifier", verifier), ("resource", resource)]
        if let secret = client.secret { form.append(("client_secret", secret)) }
        let data = try await post(metadata.tokenEndpoint, form: form)
        let tokens = try MCPOAuthWire.tokenSet(from: data, now: now(), client: client, issuer: metadata.issuer,
                                               tokenEndpoint: metadata.tokenEndpoint, resource: resource, previous: nil)
        try save(tokens, for: serverID)
    }

    // MARK: Refresh

    private func refreshed(_ id: UUID, from tokens: OAuthTokenSet) async throws -> OAuthTokenSet? {
        if let running = refreshing[id] { return try await running.value }
        let task = Task { @MainActor () -> OAuthTokenSet? in
            guard let refresh = tokens.refreshToken else { return nil }
            var form = [("grant_type", "refresh_token"), ("refresh_token", refresh),
                        ("client_id", tokens.clientID), ("resource", tokens.resource)]
            if let secret = tokens.clientSecret { form.append(("client_secret", secret)) }
            let data = try await self.post(tokens.tokenEndpoint, form: form)
            let updated = try MCPOAuthWire.tokenSet(from: data, now: self.now(), client: (tokens.clientID, tokens.clientSecret),
                                                    issuer: tokens.issuer, tokenEndpoint: tokens.tokenEndpoint,
                                                    resource: tokens.resource, previous: tokens)
            try self.save(updated, for: id)
            return updated
        }
        refreshing[id] = task
        defer { refreshing[id] = nil }
        do {
            return try await task.value
        } catch MCPOAuthError.tokenRequestFailed {
            signOut(serverID: id) // the server refused the refresh token: sign in again
            return nil
        }
    }

    // MARK: Discovery

    /// An unauthenticated request, to read what the server asks for.
    private func probe(_ url: URL) async throws -> MCPAuthChallenge {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = MCPClientWire.initializeRequest(id: 0)
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 401 else { throw MCPOAuthError.notRequired }
        return MCPAuthChallenge.parse(http.value(forHTTPHeaderField: "WWW-Authenticate") ?? "")
    }

    private struct Discovery {
        var issuer: URL
        var scopes: [String] = []
        var resource: String?
    }

    private func authorizationServer(for server: URL, challenge: MCPAuthChallenge) async throws -> Discovery {
        var candidates: [URL] = []
        if let hinted = challenge.resourceMetadata, MCPOAuthWire.isAllowedEndpoint(hinted), let url = URL(string: hinted) {
            candidates.append(url)
        }
        candidates += MCPOAuthWire.protectedResourceURLs(for: server)
        for candidate in candidates {
            guard let object = await fetchObject(candidate),
                  let first = (object["authorization_servers"] as? [String])?.first,
                  MCPOAuthWire.isAllowedEndpoint(first), let issuer = URL(string: first) else { continue }
            return Discovery(issuer: issuer, scopes: (object["scopes_supported"] as? [String]) ?? [],
                             resource: object["resource"] as? String)
        }
        // Older servers are their own authorization server.
        guard var parts = URLComponents(url: server, resolvingAgainstBaseURL: false) else { throw MCPOAuthError.noAuthorizationServer }
        parts.path = ""
        parts.query = nil
        guard let origin = parts.url else { throw MCPOAuthError.noAuthorizationServer }
        return Discovery(issuer: origin)
    }

    private func serverMetadata(issuer: URL) async throws -> OAuthServerMetadata {
        let expected = issuer.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        for url in MCPOAuthWire.authorizationServerMetadataURLs(issuer: issuer) {
            guard let data = await fetchData(url),
                  let metadata = try? JSONDecoder().decode(OAuthServerMetadata.self, from: data),
                  metadata.issuer.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == expected else { continue }
            for endpoint in [metadata.authorizationEndpoint, metadata.tokenEndpoint] + [metadata.registrationEndpoint].compactMap({ $0 })
            where !MCPOAuthWire.isAllowedEndpoint(endpoint) {
                throw MCPOAuthError.insecureEndpoint(endpoint)
            }
            guard metadata.codeChallengeMethodsSupported?.contains("S256") == true else { throw MCPOAuthError.pkceUnsupported }
            return metadata
        }
        throw MCPOAuthError.metadataNotFound
    }

    private func register(with metadata: OAuthServerMetadata, redirect: String) async throws -> (id: String, secret: String?) {
        guard let endpoint = metadata.registrationEndpoint else { throw MCPOAuthError.needsClientID }
        var request = URLRequest(url: URL(string: endpoint)!, timeoutInterval: 15) // validated as https/localhost
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try MCPOAuthWire.registrationBody(redirectURI: redirect)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = object["client_id"] as? String else {
            throw MCPOAuthError.registrationFailed(String(decoding: data.prefix(200), as: UTF8.self))
        }
        return (id, object["client_secret"] as? String)
    }

    // MARK: Plumbing

    private func fetchData(_ url: URL) async -> Data? {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200, data.count < 1_000_000 else { return nil }
        return data
    }

    private func fetchObject(_ url: URL) async -> [String: Any]? {
        guard let data = await fetchData(url) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private func post(_ endpoint: String, form: [(String, String)]) async throws -> Data {
        guard MCPOAuthWire.isAllowedEndpoint(endpoint), let url = URL(string: endpoint) else {
            throw MCPOAuthError.insecureEndpoint(endpoint)
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = MCPOAuthWire.formBody(form)
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            // 4xx: the server answered "no" (JSON error); other failures are not a verdict on the token.
            if (400..<500).contains(http.statusCode) {
                let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                throw MCPOAuthError.tokenRequestFailed((object?["error_description"] as? String) ?? (object?["error"] as? String)
                                                       ?? "HTTP \(http.statusCode)")
            }
            throw MCPTransportError.http(http.statusCode, "")
        }
        return data
    }

    private static func key(_ id: UUID) -> String { "\(id.uuidString).oauth" }

    private func stored(_ id: UUID) -> OAuthTokenSet? {
        secrets.secret(for: Self.key(id)).flatMap { try? JSONDecoder().decode(OAuthTokenSet.self, from: Data($0.utf8)) }
    }

    private func save(_ tokens: OAuthTokenSet, for id: UUID) throws {
        let data = try JSONEncoder().encode(tokens)
        try secrets.setSecret(String(decoding: data, as: UTF8.self), for: Self.key(id))
    }

    private static func randomToken(bytes: Int) -> String {
        base64URL(Data((0..<bytes).map { _ in UInt8.random(in: .min ... .max) }))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// One-shot HTTP listener on 127.0.0.1 that receives the OAuth redirect (`/callback?code=...&state=...`).
final class LoopbackReceiver: @unchecked Sendable {
    private let queue = DispatchQueue(label: "freya.oauth.loopback")
    private let lock = NSLock()
    private var listener: NWListener?
    private var waiter: CheckedContinuation<[String: String], Error>?
    private var result: Result<[String: String], Error>?

    /// Starts listening on a free port and returns it.
    func start(port: UInt16? = nil) async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1",
                                                               port: port.flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
        return try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.fire(), let port = listener.port?.rawValue { continuation.resume(returning: port) }
                case .failed(let error):
                    if once.fire() { continuation.resume(throwing: error) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    /// Waits for the redirect, at most `timeout` seconds.
    func callback(timeout: TimeInterval) async throws -> [String: String] {
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.finish(.failure(MCPOAuthError.timedOut)) }
        return try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if let result {
                lock.unlock()
                continuation.resume(with: result)
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }

    func stop() {
        listener?.cancel()
        finish(.failure(MCPOAuthError.timedOut))
    }

    private func finish(_ outcome: Result<[String: String], Error>) {
        lock.lock()
        guard result == nil else { lock.unlock(); return }
        result = outcome
        let pending = waiter
        waiter = nil
        lock.unlock()
        pending?.resume(with: outcome)
        listener?.cancel()
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            defer { connection.cancel() }
            guard let self, let data, let request = String(data: data, encoding: .utf8),
                  let line = request.split(separator: "\r\n").first else { return }
            let parts = line.split(separator: " ")
            guard parts.count >= 2, parts[0] == "GET", let components = URLComponents(string: String(parts[1])),
                  components.path == "/callback" else {
                connection.send(content: Self.response("Not found", status: "404 Not Found"), completion: .idempotent)
                return
            }
            var query: [String: String] = [:]
            for item in components.queryItems ?? [] { query[item.name] = item.value ?? "" }
            connection.send(content: Self.response("Signed in. You can close this window and return to Freya."),
                            completion: .idempotent)
            self.finish(.success(query))
        }
    }

    private static func response(_ text: String, status: String = "200 OK") -> Data {
        let body = "<html><body style=\"font-family:-apple-system;padding:3em\"><h3>\(text)</h3></body></html>"
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\n"
            + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
        return Data((head + body).utf8)
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    func fire() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if fired { return false }
        fired = true
        return true
    }
}
