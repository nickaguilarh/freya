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
    /// Most recent messages sent as context, to bound token use.
    static let maxHistory = 20

    enum StreamEvent: Equatable {
        case delta(String)
        case done
        case ignore
    }

    // MARK: Requests

    static func makeChatRequest(config: AssistantRequestConfig,
                                token: String?,
                                history: [ChatMessage]) throws -> URLRequest {
        var request = URLRequest(url: try endpoint(config: config, token: token, path: "chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if config.stream { request.setValue("text/event-stream", forHTTPHeaderField: "Accept") }

        var messages: [[String: String]] = []
        let instructions = config.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !instructions.isEmpty { messages.append(["role": "system", "content": instructions]) }
        for message in history.suffix(maxHistory) {
            switch message.role {
            case .user: messages.append(["role": "user", "content": message.text])
            case .assistant: messages.append(["role": "assistant", "content": message.text])
            case .error: continue // local notices, not part of the conversation
            }
        }

        let body: [String: Any] = ["model": config.model, "messages": messages, "stream": config.stream]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return authorize(request, token: token)
    }

    /// `GET {base}/models`: a cheap authenticated call used by "Test connection".
    static func makeModelsRequest(config: AssistantRequestConfig, token: String?) throws -> URLRequest {
        var request = URLRequest(url: try endpoint(config: config, token: token, path: "models"))
        request.httpMethod = "GET"
        return authorize(request, token: token)
    }

    /// Validates the base URL (and the token when one is required) before anything is built.
    private static func endpoint(config: AssistantRequestConfig, token: String?, path: String) throws -> URL {
        try validate(baseURL: config.baseURL)
        if config.requiresToken && (token?.isEmpty ?? true) { throw AssistantError.missingToken }
        let base = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = base.hasSuffix("/") ? String(base.dropLast()) : base
        guard let url = URL(string: "\(trimmed)/\(path)") else { throw AssistantError.invalidBaseURL }
        return url
    }

    /// Adds the bearer token. Only reached after `endpoint` validated the URL, so a token is never
    /// attached to a malformed or insecure one.
    private static func authorize(_ request: URLRequest, token: String?) -> URLRequest {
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

    /// One line of a server-sent-events stream.
    static func parseStreamLine(_ line: String) -> StreamEvent {
        guard line.hasPrefix("data:") else { return .ignore } // comments, blank keep-alives
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return .done }
        guard let data = payload.data(using: .utf8),
              let chunk = try? JSONDecoder().decode(StreamChunk.self, from: data),
              let content = chunk.choices.first?.delta?.content, !content.isEmpty else {
            return .ignore
        }
        return .delta(content)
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

    private struct StreamChunk: Decodable {
        struct Choice: Decodable { struct Delta: Decodable { let content: String? }; let delta: Delta? }
        let choices: [Choice]
    }

    private struct ModelList: Decodable {
        struct Item: Decodable { let id: String; let created: Int? }
        let data: [Item]
    }

    private struct Completion: Decodable {
        struct Choice: Decodable { struct Message: Decodable { let content: String? }; let message: Message? }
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
                                  text: String, model: String, voice: String) throws -> URLRequest {
        var request = URLRequest(url: try endpoint(config: config, token: token, path: "audio/speech"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["model": model, "voice": voice, "input": text, "response_format": "mp3"]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return authorize(request, token: token)
    }
}
