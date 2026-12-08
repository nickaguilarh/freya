import Foundation
import Network

// MARK: - Minimal HTTP/1.1 types and parser (pure)

struct MCPHTTPRequest: Sendable {
    var method: String
    var target: String
    /// Header names lowercased.
    var headers: [String: String]
    var body: Data

    var path: String { String(target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "") }
}

struct MCPHTTPResponse: Sendable {
    var status: Int
    var headers: [String: String] = [:]
    var body = Data()

    static func status(_ code: Int, _ headers: [String: String] = [:]) -> MCPHTTPResponse {
        MCPHTTPResponse(status: code, headers: headers)
    }

    static func json(_ body: Data) -> MCPHTTPResponse {
        MCPHTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: body)
    }

    var serialized: Data {
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 202: reason = "Accepted"
        case 400: reason = "Bad Request"
        case 401: reason = "Unauthorized"
        case 403: reason = "Forbidden"
        case 404: reason = "Not Found"
        case 405: reason = "Method Not Allowed"
        case 408: reason = "Request Timeout"
        case 411: reason = "Length Required"
        case 413: reason = "Payload Too Large"
        case 501: reason = "Not Implemented"
        default: reason = "Error"
        }
        var all = headers
        all["Content-Length"] = String(body.count)
        all["Connection"] = "close"
        all["Cache-Control"] = "no-store"
        all["X-Content-Type-Options"] = "nosniff"
        var text = "HTTP/1.1 \(status) \(reason)\r\n"
        for (name, value) in all.sorted(by: { $0.key < $1.key }) { text += "\(name): \(value)\r\n" }
        text += "\r\n"
        return Data(text.utf8) + body
    }
}

enum MCPHTTPParser {
    enum Result {
        case needMore
        case request(MCPHTTPRequest)
        case reject(MCPHTTPResponse)
    }

    static let maxHeaderBytes = 16 * 1024

    static func parse(_ buffer: Data, maxBytes: Int) -> Result {
        let terminator = Data("\r\n\r\n".utf8)
        guard let end = buffer.range(of: terminator) else {
            return buffer.count > maxHeaderBytes ? .reject(.status(413)) : .needMore
        }
        let headEnd = end.lowerBound - buffer.startIndex
        if headEnd > maxHeaderBytes { return .reject(.status(413)) }
        guard let head = String(data: buffer.prefix(headEnd), encoding: .utf8) else { return .reject(.status(400)) }

        let lines = head.components(separatedBy: "\r\n")
        let requestLine = lines[0].split(separator: " ", omittingEmptySubsequences: false)
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1."), !requestLine[0].isEmpty,
              requestLine[1].hasPrefix("/") else { return .reject(.status(400)) }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if line.first == " " || line.first == "\t" { return .reject(.status(400)) }
            guard let colon = line.firstIndex(of: ":") else { return .reject(.status(400)) }
            let name = line[..<colon].lowercased()
            if name.isEmpty || name.contains(" ") || name.contains("\t") { return .reject(.status(400)) }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            // A repeated security-relevant header is ambiguous: refuse instead of picking one.
            if headers[name] != nil, ["content-length", "authorization", "host", "origin"].contains(name) {
                return .reject(.status(400))
            }
            headers[name] = value
        }
        if headers["transfer-encoding"] != nil { return .reject(.status(501)) }

        let method = String(requestLine[0])
        var length = 0
        if let raw = headers["content-length"] {
            guard !raw.isEmpty, raw.count <= 9, raw.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let parsed = Int(raw) else { return .reject(.status(400)) }
            length = parsed
        } else if method == "POST" {
            return .reject(.status(411))
        }
        let bodyStart = headEnd + terminator.count
        if bodyStart + length > maxBytes { return .reject(.status(413)) }
        if buffer.count < bodyStart + length { return .needMore }

        let from = buffer.startIndex + bodyStart
        let body = Data(buffer[from..<(from + length)])
        return .request(MCPHTTPRequest(method: method, target: String(requestLine[1]), headers: headers, body: body))
    }
}

// MARK: - Connection

/// One accepted socket: reads a single request, answers, closes. All state lives on `queue`.
private final class MCPHTTPConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let maxBytes: Int
    private let readTimeout: TimeInterval
    private let dispatch: @Sendable (MCPHTTPRequest) async -> MCPHTTPResponse
    private var buffer = Data()
    private var timeout: DispatchWorkItem?

    init(connection: NWConnection, queue: DispatchQueue, maxBytes: Int, readTimeout: TimeInterval,
         dispatch: @escaping @Sendable (MCPHTTPRequest) async -> MCPHTTPResponse) {
        self.connection = connection
        self.queue = queue
        self.maxBytes = maxBytes
        self.readTimeout = readTimeout
        self.dispatch = dispatch
    }

    func start() {
        // Defense in depth: the listener is bound to 127.0.0.1, still refuse any non-loopback peer.
        guard Self.isLoopback(connection.endpoint) else {
            connection.cancel()
            return
        }
        connection.start(queue: queue)
        // One one-shot timer per connection (not a polling loop): slow or silent peers are dropped.
        let item = DispatchWorkItem { [connection] in connection.cancel() }
        timeout = item
        queue.asyncAfter(deadline: .now() + readTimeout, execute: item)
        receive()
    }

    private static func isLoopback(_ endpoint: NWEndpoint) -> Bool {
        guard case let .hostPort(host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let address): return address.isLoopback
        case .ipv6(let address): return address.isLoopback
        default: return false
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, isComplete, error in
            if let data { buffer.append(data) }
            switch MCPHTTPParser.parse(buffer, maxBytes: maxBytes) {
            case .request(let request):
                timeout?.cancel()
                Task {
                    let response = await dispatch(request)
                    queue.async { self.send(response) }
                }
            case .reject(let response):
                timeout?.cancel()
                send(response)
            case .needMore:
                if error != nil || isComplete { connection.cancel() } else { receive() }
            }
        }
    }

    private func send(_ response: MCPHTTPResponse) {
        connection.send(content: response.serialized, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { [connection] _ in connection.cancel() })
    }
}

// MARK: - Server

private struct WeakServer: @unchecked Sendable {
    weak var server: MCPHTTPServer?
    init(_ server: MCPHTTPServer) { self.server = server }
}

/// MCP over HTTP on `127.0.0.1` only. `POST /mcp` with `Authorization: Bearer <token>`.
/// Order of checks: Host and Origin (DNS rebinding), token, route, method, body.
@MainActor
final class MCPHTTPServer {
    enum State: Equatable {
        case stopped
        case running(Int)
        case failed(String)
    }

    enum StartError: Error, Equatable {
        case invalidPort
        case missingToken
    }

    nonisolated static let maxRequestBytes = 256 * 1024
    nonisolated static let readTimeout: TimeInterval = 10
    static let route = "/mcp"

    private(set) var state: State = .stopped {
        didSet { if oldValue != state { onStateChange?(state) } }
    }
    var onStateChange: ((State) -> Void)?

    private let handler: MCPHandler
    private let token: () -> String?
    private let queue = DispatchQueue(label: "com.freya.mcp.http")
    private var listener: NWListener?
    private var generation = 0

    init(handler: MCPHandler, token: @escaping () -> String?) {
        self.handler = handler
        self.token = token
    }

    /// `port` 0 lets the system pick one (tests); the real port is in `.running`.
    func start(port: Int) throws {
        stop()
        guard (0...65535).contains(port), let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            throw StartError.invalidPort
        }
        guard Self.isUsable(token()) else { throw StartError.missingToken }

        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
        let listener = try NWListener(using: parameters)

        generation += 1
        let current = generation
        let queue = self.queue
        let weakServer = WeakServer(self)
        listener.newConnectionHandler = { connection in
            MCPHTTPConnection(
                connection: connection, queue: queue,
                maxBytes: MCPHTTPServer.maxRequestBytes, readTimeout: MCPHTTPServer.readTimeout,
                dispatch: { request in
                    await weakServer.server?.respond(to: request, generation: current) ?? .status(503)
                }
            ).start()
        }
        listener.stateUpdateHandler = { [weak listener] newState in
            switch newState {
            case .ready:
                let bound = Int(listener?.port?.rawValue ?? nwPort.rawValue)
                Task { @MainActor in weakServer.server?.update(.running(bound), generation: current) }
            case .failed(let error):
                listener?.cancel()
                Task { @MainActor in weakServer.server?.update(.failed(error.localizedDescription), generation: current) }
            default:
                break
            }
        }
        self.listener = listener
        listener.start(queue: queue)
    }

    func stop() {
        generation += 1
        listener?.cancel()
        listener = nil
        state = .stopped
    }

    private func update(_ newState: State, generation: Int) {
        guard generation == self.generation else { return }
        if case .failed = newState { listener = nil }
        state = newState
    }

    // MARK: Request handling

    private func respond(to request: MCPHTTPRequest, generation: Int) async -> MCPHTTPResponse {
        guard generation == self.generation, listener != nil else { return .status(503) }

        guard let host = request.headers["host"], Self.isLocalHost(host) else { return .status(403) }
        if let origin = request.headers["origin"], !Self.isLocalOrigin(origin) { return .status(403) }

        guard Self.isAuthorized(header: request.headers["authorization"], token: token()) else {
            return .status(401, ["WWW-Authenticate": "Bearer"])
        }
        guard request.path == Self.route else { return .status(404) }
        guard request.method == "POST" else { return .status(405, ["Allow": "POST"]) }

        guard let reply = await handler.handle(body: request.body) else { return .status(202) }
        return .json(reply)
    }

    // MARK: Checks (static, pure)

    static func isUsable(_ token: String?) -> Bool {
        guard let token else { return false }
        return !token.isEmpty
    }

    static func isAuthorized(header: String?, token: String?) -> Bool {
        guard let token, !token.isEmpty, let header else { return false }
        let parts = header.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return false }
        let presented = parts[1].trimmingCharacters(in: .whitespaces)
        return constantTimeEquals(Array(presented.utf8), Array(token.utf8))
    }

    /// Compares every byte of the longer input; the length difference is folded into the result.
    static func constantTimeEquals(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        var diff = UInt(lhs.count ^ rhs.count)
        for index in 0..<max(lhs.count, rhs.count) {
            let a = index < lhs.count ? lhs[index] : 0
            let b = index < rhs.count ? rhs[index] : 0
            diff |= UInt(a ^ b)
        }
        return diff == 0
    }

    private static let localHosts: Set<String> = ["localhost", "127.0.0.1", "[::1]"]

    /// `Host` header: `localhost`, `127.0.0.1` or `[::1]`, optional port.
    static func isLocalHost(_ value: String) -> Bool {
        var host = value.lowercased()
        if host.hasPrefix("["), let close = host.firstIndex(of: "]") {
            host = String(host[...close])
        } else if let colon = host.lastIndex(of: ":") {
            host = String(host[..<colon])
        }
        return localHosts.contains(host)
    }

    /// `Origin` header (only checked when present): an http(s) origin on a loopback host.
    static func isLocalOrigin(_ value: String) -> Bool {
        guard let components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }
}
