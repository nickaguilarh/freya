import Foundation

enum MCPClientError: LocalizedError, Equatable {
    case rpc(code: Int, message: String)
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .rpc(_, let message): return message
        case .invalid(let detail): return "Invalid MCP response: \(detail)"
        }
    }
}

/// MCP client side of JSON-RPC 2.0 (revision 2025-03-26). Pure: builds request bodies and parses response
/// bodies; knows nothing about processes or sockets.
enum MCPClientWire {
    static let protocolVersion = "2025-03-26"
    static let clientName = "freya"

    // MARK: Requests

    static func initializeRequest(id: Int, clientVersion: String = "1.0") -> Data {
        request(id: id, method: "initialize", params: [
            "protocolVersion": protocolVersion,
            "capabilities": [String: Any](),
            "clientInfo": ["name": clientName, "version": clientVersion]
        ])
    }

    static func initializedNotification() -> Data {
        encode(["jsonrpc": "2.0", "method": "notifications/initialized"])
    }

    static func toolsListRequest(id: Int, cursor: String? = nil) -> Data {
        request(id: id, method: "tools/list", params: cursor.map { ["cursor": $0] })
    }

    /// `argumentsJSON` must be a JSON object (empty text means no arguments).
    static func toolsCallRequest(id: Int, name: String, argumentsJSON: String) throws -> Data {
        let text = argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        var arguments: [String: Any] = [:]
        if !text.isEmpty {
            guard let parsed = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
                throw MCPClientError.invalid("arguments must be a JSON object")
            }
            arguments = parsed
        }
        return request(id: id, method: "tools/call", params: ["name": name, "arguments": arguments])
    }

    /// The `id` of a message as a comparable key (`"1"`, or `"s:abc"` for strings); nil for notifications.
    static func idKey(of message: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: message) as? [String: Any] else { return nil }
        return idKey(object["id"])
    }

    static func idKey(_ id: Any?) -> String? {
        switch id {
        case let number as NSNumber: return number.stringValue
        case let text as String: return "s:" + text
        default: return nil
        }
    }

    // MARK: Responses

    struct ServerInfo: Equatable {
        var name: String
        var protocolVersion: String
    }

    static func parseInitialize(_ data: Data) throws -> ServerInfo {
        let result = try resultObject(data)
        let info = result["serverInfo"] as? [String: Any]
        return ServerInfo(name: info?["name"] as? String ?? "", protocolVersion: result["protocolVersion"] as? String ?? "")
    }

    static func parseToolsList(_ data: Data) throws -> (tools: [AIToolSpec], nextCursor: String?) {
        let result = try resultObject(data)
        guard let list = result["tools"] as? [[String: Any]] else { throw MCPClientError.invalid("missing tools") }
        let tools: [AIToolSpec] = list.compactMap { item in
            guard let name = item["name"] as? String, !name.isEmpty else { return nil }
            let schema = item["inputSchema"] as? [String: Any] ?? ["type": "object"]
            let schemaData = (try? JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys])) ?? Data("{}".utf8)
            let annotations = item["annotations"] as? [String: Any]
            return AIToolSpec(name: name,
                              description: item["description"] as? String ?? "",
                              inputSchemaJSON: String(decoding: schemaData, as: UTF8.self),
                              readOnly: annotations?["readOnlyHint"] as? Bool == true)
        }
        let cursor = result["nextCursor"] as? String
        return (tools, cursor?.isEmpty == false ? cursor : nil)
    }

    /// Text parts are joined with a newline; other content kinds become a short placeholder.
    static func parseToolCall(_ data: Data) throws -> AIToolResult {
        let result = try resultObject(data)
        var parts: [String] = []
        for item in result["content"] as? [[String: Any]] ?? [] {
            switch item["type"] as? String {
            case "text":
                parts.append(item["text"] as? String ?? "")
            case "resource":
                let resource = item["resource"] as? [String: Any]
                parts.append(resource?["text"] as? String ?? "[resource \(resource?["uri"] as? String ?? "")]")
            case let other?:
                parts.append("[\(other) content omitted]")
            default:
                break
            }
        }
        if parts.isEmpty, let structured = result["structuredContent"],
           let json = try? JSONSerialization.data(withJSONObject: structured, options: [.sortedKeys]) {
            parts.append(String(decoding: json, as: UTF8.self))
        }
        return AIToolResult(text: parts.joined(separator: "\n"), isError: result["isError"] as? Bool == true)
    }

    /// The `result` of a response, or a thrown `MCPClientError.rpc` when it holds an `error`.
    static func resultObject(_ data: Data) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MCPClientError.invalid("not a JSON object")
        }
        if let error = object["error"] as? [String: Any] {
            throw MCPClientError.rpc(code: error["code"] as? Int ?? 0, message: error["message"] as? String ?? "Unknown error")
        }
        guard let result = object["result"] as? [String: Any] else { throw MCPClientError.invalid("missing result") }
        return result
    }

    // MARK: Private

    private static func request(id: Int, method: String, params: [String: Any]?) -> Data {
        var object: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        if let params { object["params"] = params }
        return encode(object)
    }

    private static func encode(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }
}
