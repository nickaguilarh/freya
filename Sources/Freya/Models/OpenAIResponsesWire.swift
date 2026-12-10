import Foundation

/// The OpenAI Responses API (`POST /responses`), used for OpenAI itself: unlike Chat Completions it allows
/// function tools while a model reasons. Pure (Foundation only), like `OpenAIWire`.
///
/// The conversation is sent stateless (`store: false`). After a tool call the model's own output items
/// (reasoning included) go back verbatim with the tool results, as the API requires; they travel as JSON
/// strings in `Turn.raw` and `WireMessage.assistantToolCalls(raw:)`.
extension OpenAIWire {
    enum ResponsesEvent: Equatable {
        case delta(String)
        /// The whole answer: its text, tool calls and output items.
        case completed(Turn)
        case failed(String)
        case ignore
    }

    static func makeResponsesRequest(config: AssistantRequestConfig, token: String?,
                                     messages wireMessages: [WireMessage], tools: [AIToolSpec]) throws -> URLRequest {
        var request = URLRequest(url: try endpoint(config: config, token: token, path: "responses"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if config.stream { request.setValue("text/event-stream", forHTTPHeaderField: "Accept") }

        var input: [[String: Any]] = []
        for message in wireMessages {
            switch message {
            case .user(let text):
                input.append(["role": "user", "content": text])
            case .assistant(let text):
                input.append(["role": "assistant", "content": text])
            case .assistantToolCalls(let text, let calls, let raw):
                let items = raw.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
                if !items.isEmpty {
                    input += items
                } else {
                    if !text.isEmpty { input.append(["role": "assistant", "content": text]) }
                    for call in calls {
                        input.append(["type": "function_call", "call_id": call.id, "name": call.name, "arguments": call.argumentsJSON])
                    }
                }
            case .tool(let callID, let content):
                input.append(["type": "function_call_output", "call_id": callID, "output": content])
            }
        }

        var body: [String: Any] = ["model": config.model, "input": input, "stream": config.stream, "store": false]
        let instructions = config.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !instructions.isEmpty { body["instructions"] = instructions }
        if !tools.isEmpty { body["tools"] = tools.map(responsesToolDefinition) }
        if let effort = config.reasoningEffort { body["reasoning"] = ["effort": effort] }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return authorize(request, token: token)
    }

    /// Flat shape. `strict` is sent explicitly as false: MCP and hand-written schemas do not meet strict mode.
    static func responsesToolDefinition(_ tool: AIToolSpec) -> [String: Any] {
        let parsed = (try? JSONSerialization.jsonObject(with: Data(tool.inputSchemaJSON.utf8))) as? [String: Any]
        return ["type": "function", "name": tool.name, "description": tool.description,
                "parameters": parsed ?? ["type": "object", "properties": [String: Any]()], "strict": false]
    }

    /// A complete (non-streaming) response.
    static func parseResponsesTurn(_ data: Data) throws -> Turn {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw AssistantError.badResponse }
        return try turn(fromResponse: object)
    }

    /// One line of the event stream. Only `data:` lines matter; the event name is repeated in their `type`.
    static func parseResponsesStreamLine(_ line: String) -> ResponsesEvent {
        guard line.hasPrefix("data:") else { return .ignore }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard let data = payload.data(using: .utf8),
              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = event["type"] as? String else { return .ignore }
        switch type {
        case "response.output_text.delta":
            return (event["delta"] as? String).map { .delta($0) } ?? .ignore
        case "response.completed", "response.incomplete":
            guard let response = event["response"] as? [String: Any],
                  let turn = try? turn(fromResponse: response) else { return .failed("The response had no output.") }
            return .completed(turn)
        case "response.failed":
            let error = (event["response"] as? [String: Any])?["error"] as? [String: Any]
            return .failed((error?["message"] as? String) ?? "The response failed.")
        case "error":
            return .failed((event["message"] as? String) ?? "The stream reported an error.")
        default:
            return .ignore
        }
    }

    private static func turn(fromResponse response: [String: Any]) throws -> Turn {
        if let error = response["error"] as? [String: Any] {
            throw AssistantError.http(status: 502, message: (error["message"] as? String) ?? "The response failed.")
        }
        guard let output = response["output"] as? [[String: Any]] else { throw AssistantError.badResponse }
        var text = ""
        var calls: [ToolCall] = []
        var raw: [String] = []
        for item in output {
            if let data = try? JSONSerialization.data(withJSONObject: item), let json = String(data: data, encoding: .utf8) { raw.append(json) }
            switch item["type"] as? String {
            case "message":
                for part in (item["content"] as? [[String: Any]]) ?? [] {
                    text += (part["text"] as? String) ?? (part["refusal"] as? String) ?? ""
                }
            case "function_call":
                guard let name = item["name"] as? String, !name.isEmpty else { continue }
                let id = (item["call_id"] as? String) ?? (item["id"] as? String) ?? "call_\(calls.count)"
                let arguments = ((item["arguments"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                calls.append(ToolCall(id: id, name: name, argumentsJSON: arguments.isEmpty ? "{}" : arguments))
            default:
                continue
            }
        }
        return Turn(text: text, toolCalls: calls, raw: raw)
    }
}
