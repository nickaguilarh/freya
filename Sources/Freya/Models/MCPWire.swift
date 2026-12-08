import Foundation

/// MCP (Model Context Protocol) over JSON-RPC 2.0, revision 2025-03-26 (Streamable HTTP, JSON
/// responses only). Pure: it turns one request body into one response body and knows nothing about
/// sockets. The HTTP adapter (`MCPHTTPServer`) feeds it.
@MainActor
final class MCPHandler {
    static let supportedProtocolVersions = ["2025-03-26", "2024-11-05"]
    static let latestProtocolVersion = "2025-03-26"

    private let tools: any AIToolRunning
    private let serverName: String
    private let version: String

    init(tools: any AIToolRunning, serverName: String = "freya", version: String) {
        self.tools = tools
        self.serverName = serverName
        self.version = version
    }

    /// Returns the response body, or nil when nothing must be sent back (notifications, or a batch
    /// made only of notifications): the HTTP layer answers 202 with no body.
    func handle(body: Data) async -> Data? {
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed])
        } catch {
            return encode(Self.error(id: NSNull(), code: -32700, message: "Parse error"))
        }

        if let batch = parsed as? [Any] {
            if batch.isEmpty {
                return encode(Self.error(id: NSNull(), code: -32600, message: "Invalid Request: empty batch"))
            }
            var responses: [[String: Any]] = []
            for item in batch {
                if let response = await process(item) { responses.append(response) }
            }
            return responses.isEmpty ? nil : encode(responses)
        }
        guard let response = await process(parsed) else { return nil }
        return encode(response)
    }

    // MARK: - Dispatch

    private func process(_ item: Any) async -> [String: Any]? {
        guard let message = item as? [String: Any] else {
            return Self.error(id: NSNull(), code: -32600, message: "Invalid Request")
        }
        let hasID = message["id"] != nil
        let id: Any = message["id"] ?? NSNull()

        // A client answering a server request (we never send any): ignore it.
        if message["method"] == nil, message["result"] != nil || message["error"] != nil { return nil }

        guard message["jsonrpc"] as? String == "2.0",
              let method = message["method"] as? String,
              Self.isValidID(id) else {
            return Self.error(id: Self.isValidID(id) ? id : NSNull(), code: -32600, message: "Invalid Request")
        }
        let params = message["params"]
        if let params, !(params is [String: Any]) {
            return hasID ? Self.error(id: id, code: -32602, message: "Invalid params: expected an object") : nil
        }
        let paramsObject = params as? [String: Any] ?? [:]

        // Notifications never get a response, known or not.
        if !hasID { return nil }

        switch method {
        case "initialize":
            return Self.result(id: id, initializeResult(paramsObject))
        case "ping":
            return Self.result(id: id, [:])
        case "tools/list":
            return Self.result(id: id, ["tools": tools.tools.map(toolDescriptor)])
        case "tools/call":
            return await callTool(id: id, params: paramsObject)
        default:
            return Self.error(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    private func initializeResult(_ params: [String: Any]) -> [String: Any] {
        let requested = params["protocolVersion"] as? String
        let negotiated = requested.flatMap { Self.supportedProtocolVersions.contains($0) ? $0 : nil }
            ?? Self.latestProtocolVersion
        return [
            "protocolVersion": negotiated,
            "capabilities": ["tools": [String: Any]()],
            "serverInfo": ["name": serverName, "version": version]
        ]
    }

    private func toolDescriptor(_ spec: AIToolSpec) -> [String: Any] {
        var schema: Any = ["type": "object"]
        if let data = spec.inputSchemaJSON.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data), parsed is [String: Any] {
            schema = parsed
        }
        return [
            "name": spec.name,
            "description": spec.description,
            "inputSchema": schema,
            "annotations": ["readOnlyHint": spec.readOnly]
        ]
    }

    private func callTool(id: Any, params: [String: Any]) async -> [String: Any] {
        guard let name = params["name"] as? String, !name.isEmpty else {
            return Self.error(id: id, code: -32602, message: "Invalid params: missing tool name")
        }
        var argumentsJSON = "{}"
        if let arguments = params["arguments"], !(arguments is NSNull) {
            guard arguments is [String: Any],
                  let data = try? JSONSerialization.data(withJSONObject: arguments),
                  let text = String(data: data, encoding: .utf8) else {
                return Self.error(id: id, code: -32602, message: "Invalid params: arguments must be an object")
            }
            argumentsJSON = text
        }
        let outcome = await tools.call(name: name, argumentsJSON: argumentsJSON)
        return Self.result(id: id, [
            "content": [["type": "text", "text": outcome.text]],
            "isError": outcome.isError
        ])
    }

    // MARK: - Helpers

    private static func isValidID(_ id: Any) -> Bool {
        if id is NSNull || id is String { return true }
        if let number = id as? NSNumber { return CFGetTypeID(number) != CFBooleanGetTypeID() }
        return false
    }

    private static func result(id: Any, _ result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private static func error(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    private func encode(_ object: Any) -> Data? {
        try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
    }
}
