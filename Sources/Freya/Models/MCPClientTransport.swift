import Foundation

enum MCPTransportError: LocalizedError, Equatable {
    /// The connection is gone (child exited, HTTP session expired). One retry after reconnecting is safe.
    case closed(String)
    case timeout
    case commandNotFound(String)
    case insecureURL
    case invalidURL
    case http(Int, String)
    case badResponse(String)
    /// HTTP 401. Carries the `WWW-Authenticate` header (may be empty).
    case unauthorized(String)

    var isConnectionLost: Bool {
        if case .closed = self { return true }
        return false
    }

    var errorDescription: String? {
        switch self {
        case .closed(let detail): return detail.isEmpty ? "The connection closed." : "The connection closed: \(detail)"
        case .timeout: return "The server did not answer in time."
        case .commandNotFound(let command): return "Command not found: \(command). Install it or use a full path."
        case .insecureURL: return "Use https, or http only for localhost."
        case .invalidURL: return "The server URL is not valid."
        case .http(let status, let body): return "HTTP \(status)\(body.isEmpty ? "" : ": \(body)")"
        case .badResponse(let detail): return "Unexpected response: \(detail)"
        case .unauthorized: return "Sign in required."
        }
    }
}

/// Port: carries JSON-RPC messages to one external MCP server.
///
/// `send` takes one complete JSON-RPC message. When it is a request (has an `id`) it returns the response
/// with the same id; when it is a notification (no `id`) it returns nil. Implementations correlate by id,
/// time out after about 30 s (`MCPTransportError.timeout`) and throw `.closed` when the connection died.
/// The first `send` may open the connection (spawn the process); `close()` is idempotent.
protocol MCPClientTransport: AnyObject, Sendable {
    func send(_ request: Data) async throws -> Data?
    func close()
}

/// A scriptable server for tests: answers `initialize`, `tools/list` (with optional pagination) and
/// `tools/call` from plain data, and records what it received.
final class FakeMCPTransport: MCPClientTransport, @unchecked Sendable {
    struct Tool {
        var name: String
        var description = ""
        /// nil = no annotations at all.
        var readOnlyHint: Bool?
        var schema: [String: Any] = ["type": "object"]

        init(name: String, description: String = "", readOnlyHint: Bool? = nil) {
            self.name = name
            self.description = description
            self.readOnlyHint = readOnlyHint
        }
    }

    private let lock = NSLock()
    private var _methods: [String] = []
    private var _calls: [(name: String, arguments: [String: Any])] = []
    private var _closed = false
    private var _dead = false

    var tools: [Tool]
    /// 0 = one page. Otherwise `tools/list` returns this many per page with a `nextCursor`.
    var pageSize = 0
    /// Throws this for every `send` (e.g. `MCPTransportError.timeout`), before anything else.
    var failure: Error?
    /// Fails only the `initialize` request with a JSON-RPC error.
    var failInitialize = false
    /// Text returned by `tools/call`; receives the tool name and arguments.
    var onCall: @Sendable (String, [String: Any]) -> (text: String, isError: Bool) = { name, _ in ("ok:\(name)", false) }

    init(tools: [Tool] = []) { self.tools = tools }

    var methods: [String] { lock.withLock { _methods } }
    var calls: [(name: String, arguments: [String: Any])] { lock.withLock { _calls } }
    var isClosed: Bool { lock.withLock { _closed } }
    /// Makes the next `send` throw `.closed`, as if the child process had exited.
    func kill() { lock.withLock { _dead = true } }

    func close() { lock.withLock { _closed = true } }

    func send(_ request: Data) async throws -> Data? {
        if let failure { throw failure }
        if lock.withLock({ _dead }) { throw MCPTransportError.closed("fake process exited") }
        guard let message = try JSONSerialization.jsonObject(with: request) as? [String: Any],
              let method = message["method"] as? String else { throw MCPTransportError.badResponse("not a request") }
        lock.withLock { _methods.append(method) }
        guard let id = message["id"] else { return nil }
        let params = message["params"] as? [String: Any] ?? [:]

        func reply(_ result: [String: Any]) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "result": result])
        }
        switch method {
        case "initialize":
            if failInitialize {
                return try JSONSerialization.data(withJSONObject: [
                    "jsonrpc": "2.0", "id": id, "error": ["code": -32000, "message": "init refused"]
                ])
            }
            return try reply(["protocolVersion": "2025-03-26", "capabilities": ["tools": [:]],
                              "serverInfo": ["name": "fake", "version": "1"]])
        case "tools/list":
            let start = Int(params["cursor"] as? String ?? "0") ?? 0
            let end = pageSize > 0 ? min(start + pageSize, tools.count) : tools.count
            var result: [String: Any] = ["tools": tools[start..<end].map(Self.json)]
            if end < tools.count { result["nextCursor"] = String(end) }
            return try reply(result)
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            lock.withLock { _calls.append((name, arguments)) }
            let outcome = onCall(name, arguments)
            return try reply(["content": [["type": "text", "text": outcome.text]], "isError": outcome.isError])
        default:
            return try JSONSerialization.data(withJSONObject: [
                "jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"]
            ])
        }
    }

    private static func json(_ tool: Tool) -> [String: Any] {
        var object: [String: Any] = ["name": tool.name, "description": tool.description, "inputSchema": tool.schema]
        if let hint = tool.readOnlyHint { object["annotations"] = ["readOnlyHint": hint] }
        return object
    }
}
