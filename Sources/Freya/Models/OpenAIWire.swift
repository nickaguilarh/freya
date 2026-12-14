import Foundation

/// Errors shown to the user, in plain words.
enum AssistantError: LocalizedError, Equatable {
    case missingToken
    case invalidBaseURL
    case insecureBaseURL
    case http(status: Int, message: String)
    case network(String)
    case emptyReply
    case badResponse

    var errorDescription: String? {
        switch self {
        case .missingToken:
            "No API key yet. Add it in Settings (the gear in the notch, or open Freya again)."
        case .invalidBaseURL:
            "The base URL in Settings isn't valid."
        case .insecureBaseURL:
            "Plain http is only allowed for local servers. Use https for remote ones."
        case .http(let status, let message):
            status == 401 ? "The API key was rejected (401). \(message)" : "Request failed (\(status)). \(message)"
        case .network(let message):
            "Network problem: \(message)"
        case .emptyReply:
            "The assistant sent an empty reply."
        case .badResponse:
            "Unexpected response from the server."
        }
    }
}

/// The OpenAI Chat Completions wire format: building requests and parsing responses.
/// Pure (Foundation only) so it can be tested without a network. Works with OpenAI itself and
/// with any OpenAI-compatible server.
enum OpenAIWire {
    /// The saved context of a message is kept whole for the history, but only this much goes back to the model.
    static let maxContext = 6000

    /// Most recent messages sent as context, to bound token use.
    static let maxHistory = 20

    enum StreamEvent: Equatable {
        case delta(String)
        /// A fragment of a tool call. `id` and `name` usually come only in the first fragment of an
        /// `index`; `argumentsFragment` is a piece of the JSON arguments text.
        case toolCallDelta(index: Int, id: String?, name: String?, argumentsFragment: String)
        case done
        case ignore
    }

    /// A tool call the model asked for.
    struct ToolCall: Equatable {
        var id: String
        var name: String
        var argumentsJSON: String
    }

    /// A message inside the tool loop: richer than `ChatMessage` (which is what the chat shows).
    enum WireMessage: Equatable {
        case user(String)
        case assistant(String)
        /// `raw` holds the model's output items as JSON (Responses API), replayed as they came.
        case assistantToolCalls(text: String, calls: [ToolCall], raw: [String] = [])
        case tool(callID: String, content: String)
    }

    /// One model answer: text and/or tool calls.
    struct Turn: Equatable {
        var text: String
        var toolCalls: [ToolCall]
        /// The output items as JSON (Responses API only).
        var raw: [String] = []
    }

    /// Joins `delta.toolCalls` fragments by index into whole calls.
    struct ToolCallAccumulator {
        private struct Partial { var id = ""; var name = ""; var arguments = "" }
        private var partials: [Int: Partial] = [:]

        var isEmpty: Bool { partials.isEmpty }

        mutating func add(index: Int, id: String?, name: String?, argumentsFragment: String) {
            var partial = partials[index] ?? Partial()
            if let id, !id.isEmpty, partial.id.isEmpty { partial.id = id }
            if let name, !name.isEmpty, name != partial.name { partial.name += name }
            partial.arguments += argumentsFragment
            partials[index] = partial
        }

        mutating func add(_ event: StreamEvent) {
            if case let .toolCallDelta(index, id, name, fragment) = event {
                add(index: index, id: id, name: name, argumentsFragment: fragment)
            }
        }

        /// In index order. A call without id gets a generated one; empty arguments become `{}`.
        var calls: [ToolCall] {
            partials.keys.sorted().compactMap { index in
                guard let partial = partials[index], !partial.name.isEmpty else { return nil }
                let args = partial.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
                return ToolCall(id: partial.id.isEmpty ? "call_\(index)" : partial.id,
                                name: partial.name,
                                argumentsJSON: args.isEmpty ? "{}" : partial.arguments)
            }
        }
    }

    // MARK: Requests

    static func makeChatRequest(config: AssistantRequestConfig,
                                token: String?,
                                history: [ChatMessage]) throws -> URLRequest {
        try makeChatRequest(config: config, token: token, messages: wireMessages(from: history), tools: [])
    }

    /// The last `maxHistory` chat messages as wire messages (local error notices are dropped).
    static func wireMessages(from history: [ChatMessage]) -> [WireMessage] {
        history.suffix(maxHistory).compactMap { message in
            switch message.role {
            case .user: .user(message.text)
            case .assistant: .assistant(message.context.map { message.text + "\n\n[\(String($0.prefix(maxContext)))]" } ?? message.text)
            case .error: nil // local notices, not part of the conversation
            }
        }
    }

    /// With a non-empty `tools`, the body also carries `tools` (function calling). Without, it is the
    /// plain chat body.
    static func makeChatRequest(config: AssistantRequestConfig,
                                token: String?,
                                messages wireMessages: [WireMessage],
                                tools: [AIToolSpec],
                                reasoningEffort: String? = nil) throws -> URLRequest {
        var request = URLRequest(url: try endpoint(config: config, token: token, path: "chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if config.stream { request.setValue("text/event-stream", forHTTPHeaderField: "Accept") }

        var messages: [[String: Any]] = []
        let instructions = config.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !instructions.isEmpty { messages.append(["role": "system", "content": instructions]) }
        for message in wireMessages {
            switch message {
            case .user(let text):
                messages.append(["role": "user", "content": text])
            case .assistant(let text):
                messages.append(["role": "assistant", "content": text])
            case .assistantToolCalls(let text, let calls, _):
                let content: Any = text.isEmpty ? NSNull() : text
                let wireCalls: [[String: Any]] = calls.map { call in
                    ["id": call.id, "type": "function",
                     "function": ["name": call.name, "arguments": call.argumentsJSON]]
                }
                messages.append(["role": "assistant", "content": content, "tool_calls": wireCalls])
            case .tool(let callID, let content):
                messages.append(["role": "tool", "tool_call_id": callID, "content": content])
            }
        }

        var body: [String: Any] = ["model": config.model, "messages": messages, "stream": config.stream]
        if !tools.isEmpty { body["tools"] = tools.map(toolDefinition) }
        if let reasoningEffort { body["reasoning_effort"] = reasoningEffort }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return authorize(request, token: token)
    }

    /// `{type:function, function:{name, description, parameters}}`. A schema that doesn't parse as a
    /// JSON object becomes an empty object schema.
    static func toolDefinition(_ tool: AIToolSpec) -> [String: Any] {
        let parsed = (try? JSONSerialization.jsonObject(with: Data(tool.inputSchemaJSON.utf8))) as? [String: Any]
        let parameters = parsed ?? ["type": "object", "properties": [String: Any]()]
        return ["type": "function",
                "function": ["name": tool.name, "description": tool.description, "parameters": parameters]]
    }

    /// `GET {base}/models`: a cheap authenticated call used by "Test connection".
    static func makeModelsRequest(config: AssistantRequestConfig, token: String?) throws -> URLRequest {
        var request = URLRequest(url: try endpoint(config: config, token: token, path: "models"))
        request.httpMethod = "GET"
        return authorize(request, token: token)
    }

    /// Validates the base URL (and the token when one is required) before anything is built.
    static func endpoint(config: AssistantRequestConfig, token: String?, path: String) throws -> URL {
        try validate(baseURL: config.baseURL)
        if config.requiresToken && (token?.isEmpty ?? true) { throw AssistantError.missingToken }
        let base = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = base.hasSuffix("/") ? String(base.dropLast()) : base
        guard let url = URL(string: "\(trimmed)/\(path)") else { throw AssistantError.invalidBaseURL }
        return url
    }

    /// Adds the bearer token. Only reached after `endpoint` validated the URL, so a token is never
    /// attached to a malformed or insecure one.
    static func authorize(_ request: URLRequest, token: String?) -> URLRequest {
        var request = request
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    /// https anywhere; plain http only for local servers, so a token never crosses the internet unencrypted.
    static func validate(baseURL: String) throws {
        let text = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(), !host.isEmpty else {
            throw AssistantError.invalidBaseURL
        }
        switch scheme {
        case "https": return
        case "http":
            let local = host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".local")
            if !local { throw AssistantError.insecureBaseURL }
        default:
            throw AssistantError.invalidBaseURL
        }
    }

    // MARK: Responses

    /// One line of a server-sent-events stream. When a chunk holds several events, the first one.
    static func parseStreamLine(_ line: String) -> StreamEvent {
        parseStreamEvents(line).first ?? .ignore
    }

    /// All the events of one line: the text delta (if any) and every tool call fragment.
    static func parseStreamEvents(_ line: String) -> [StreamEvent] {
        guard line.hasPrefix("data:") else { return [.ignore] } // comments, blank keep-alives
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return [.done] }
        guard let data = payload.data(using: .utf8),
              let chunk = try? JSONDecoder().decode(StreamChunk.self, from: data),
              let delta = chunk.choices.first?.delta else {
            return [.ignore]
        }
        var events: [StreamEvent] = []
        if let content = delta.content, !content.isEmpty { events.append(.delta(content)) }
        for (position, call) in (delta.toolCalls ?? []).enumerated() {
            events.append(.toolCallDelta(index: call.index ?? position, id: call.id,
                                         name: call.function?.name,
                                         argumentsFragment: call.function?.arguments ?? ""))
        }
        return events.isEmpty ? [.ignore] : events
    }

    /// A complete response with its tool calls, if any. Content may be null when tools are called.
    static func parseTurn(_ data: Data) throws -> Turn {
        guard let completion = try? JSONDecoder().decode(Completion.self, from: data),
              let message = completion.choices.first?.message else {
            throw AssistantError.badResponse
        }
        var accumulator = ToolCallAccumulator()
        for (position, call) in (message.toolCalls ?? []).enumerated() {
            accumulator.add(index: call.index ?? position, id: call.id, name: call.function?.name,
                            argumentsFragment: call.function?.arguments ?? "")
        }
        let calls = accumulator.calls
        guard message.content != nil || !calls.isEmpty else { throw AssistantError.badResponse }
        return Turn(text: message.content ?? "", toolCalls: calls)
    }

    /// A complete (non-streaming) response.
    static func parseCompletion(_ data: Data) throws -> String {
        guard let completion = try? JSONDecoder().decode(Completion.self, from: data),
              let content = completion.choices.first?.message?.content else {
            throw AssistantError.badResponse
        }
        return content
    }

    /// Model ids from `GET /models`, newest first. With `chatOnly`, drops embedding, speech, image,
    /// moderation and similar models, which can't answer a chat.
    static func parseModels(_ data: Data, chatOnly: Bool) throws -> [String] {
        guard let list = try? JSONDecoder().decode(ModelList.self, from: data) else {
            throw AssistantError.badResponse
        }
        var seen = Set<String>()
        let models = list.data
            .filter { seen.insert($0.id).inserted }
            .filter { !chatOnly || isChatModel($0.id) }
            .sorted { ($0.created ?? 0, $1.id) > ($1.created ?? 0, $0.id) }
        return models.map(\.id)
    }

    static func isChatModel(_ id: String) -> Bool {
        let id = id.lowercased()
        let chatFamilies = ["gpt-", "chatgpt-", "o1", "o3", "o4"]
        let notChat = ["audio", "realtime", "transcribe", "tts", "image", "embedding", "moderation",
                       "instruct", "search", "whisper", "dall-e"]
        return chatFamilies.contains { id.hasPrefix($0) } && !notChat.contains { id.contains($0) }
    }

    /// Turns an error response into the server's own message when it sent one.
    static func httpError(status: Int, body: Data) -> AssistantError {
        let message = (try? JSONDecoder().decode(ErrorBody.self, from: body))?.text ?? ""
        return .http(status: status, message: message)
    }

    // MARK: Wire types

    private struct ToolCallWire: Decodable {
        struct Function: Decodable { let name: String?; let arguments: String? }
        let index: Int?
        let id: String?
        let function: Function?
    }

    private struct StreamChunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                let content: String?
                let toolCalls: [ToolCallWire]?
                enum CodingKeys: String, CodingKey { case content; case toolCalls = "tool_calls" }
            }
            let delta: Delta?
        }
        let choices: [Choice]
    }

    private struct ModelList: Decodable {
        struct Item: Decodable { let id: String; let created: Int? }
        let data: [Item]
    }

    private struct Completion: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                let content: String?
                let toolCalls: [ToolCallWire]?
                enum CodingKeys: String, CodingKey { case content; case toolCalls = "tool_calls" }
            }
            let message: Message?
        }
        let choices: [Choice]
    }

    /// Handles both `{"error":{"message":"…"}}` and `{"error":"…"}` / `{"message":"…"}`.
    private struct ErrorBody: Decodable {
        struct Nested: Decodable { let message: String? }
        let error: Nested?
        let plainError: String?
        let message: String?

        enum CodingKeys: String, CodingKey { case error, message }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            error = try? c.decode(Nested.self, forKey: .error)
            plainError = try? c.decode(String.self, forKey: .error)
            message = try? c.decode(String.self, forKey: .message)
        }

        var text: String { error?.message ?? plainError ?? message ?? "" }
    }

    // MARK: Audio

    /// `POST {base}/audio/transcriptions` (speech to text). `audio` is a WAV file. The language is
    /// left for the model to detect, so the user can switch languages freely.
    static func makeTranscriptionRequest(config: AssistantRequestConfig, token: String?,
                                         audio: Data, model: String) throws -> URLRequest {
        var request = URLRequest(url: try endpoint(config: config, token: token, path: "audio/transcriptions"))
        request.httpMethod = "POST"
        let boundary = "freya-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("model", model)
        field("response_format", "json")
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(audio)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        request.httpBody = body
        return authorize(request, token: token)
    }

    /// `{"text": "…"}`
    static func parseTranscription(_ data: Data) throws -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = object["text"] as? String else { throw AssistantError.badResponse }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `POST {base}/audio/speech` (text to speech); the response body is the audio (MP3).
    static func makeSpeechRequest(config: AssistantRequestConfig, token: String?,
                                  text: String, model: String, voice: String,
                                  instructions: String? = nil) throws -> URLRequest {
        var request = URLRequest(url: try endpoint(config: config, token: token, path: "audio/speech"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["model": model, "voice": voice, "input": text, "response_format": "mp3"]
        if let instructions, !instructions.isEmpty { body["instructions"] = instructions }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return authorize(request, token: token)
    }
}
