import Foundation

/// Adapter: talks to OpenAI, or to any OpenAI-compatible server, using only `URLSession`.
/// Reads the settings and the token on every call, so changes apply immediately.
@MainActor
final class OpenAICompatibleClient: AssistantPort, ModelCatalogPort, TextCompletionPort {
    private let settings: AppSettings
    private let session: URLSession
    private let tools: (any AIToolRunning)?
    /// Tool calls of the reply in progress; turned into the message context by `takeToolContext()`.
    private var chatSteps: [AutomationRunTrace.Step] = []
    /// Set when the server refused the request with tools and the reply was written without them.
    private var toolsRejected: String?
    /// Some models (gpt-5 family) refuse function tools on `chat/completions` while they reason. Once the server
    /// says so, every request sends `reasoning_effort: none` so tools keep working.
    private var reasoningEffort: String?
    /// Set when the Responses API refused the first request of a reply and Chat Completions took over. It stays
    /// for the session and goes into the message context, so the cause is never hidden.
    private var responsesFallback: String?

    /// Most requests one reply may make when the model keeps asking for tools.
    static let maxToolRounds = 6
    /// Unattended automations gather from several sources (Slack, git, calendar) before answering, so they get more.
    static let maxAutomationToolRounds = 20
    static let noToolsNotice = "\n\n(Answered without tools: the server rejected the request with them. Details in the history.)"
    static let toolLimitNotice = "\n\n(Stopped: too many tool calls in a row.)"

    init(settings: AppSettings, session: URLSession? = nil, tools: (any AIToolRunning)? = nil) {
        self.settings = settings
        self.session = session ?? Self.makeSession()
        self.tools = tools
    }

    /// No cache and no cookies: nothing about the conversation is kept on disk. Short timeouts,
    /// because a hung request would keep the notch open (`isBusy`).
    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30   // max silence between bytes
        configuration.timeoutIntervalForResource = 180 // max total time
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }

    // MARK: AssistantPort

    func reply(to history: [ChatMessage]) -> AsyncThrowingStream<String, Error> {
        let config = settings.assistantConfig
        let token = settings.token()
        let specs = activeToolSpecs()
        chatSteps = []
        toolsRejected = nil

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.run(config: config, token: token,
                                       messages: OpenAIWire.wireMessages(from: history),
                                       specs: specs, runner: self.tools, into: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Self.map(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func takeToolContext() -> String? {
        defer { chatSteps = [] }
        defer { toolsRejected = nil }
        let notes = [toolsRejected, responsesFallback].compactMap { $0 }
        return AutomationRunTrace.toolCallsContext(chatSteps, note: notes.isEmpty ? nil : notes.joined(separator: "\n"))
    }

    /// Runs one prompt unattended with an explicit tool set and returns the final text. Used by
    /// automations: ignores the in-app `assistantEnabled` switch, never streams, and uses `system`
    /// instead of the personal assistant instructions.
    func run(prompt: String, system: String, tools: any AIToolRunning) async throws -> String {
        var config = settings.assistantConfig
        config.instructions = settings.preferences.personalization.applyingLanguage(to: system)
        config.stream = false
        let token = settings.token()
        let specs = tools.tools
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        do {
            try await run(config: config, token: token, messages: [.user(prompt)],
                          specs: specs, runner: tools, maxRounds: Self.maxAutomationToolRounds, recordsChat: false, into: continuation)
            continuation.finish()
        } catch {
            continuation.finish()
            throw Self.map(error)
        }
        var text = ""
        for try await chunk in stream { text += chunk }
        let result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.isEmpty { throw AssistantError.emptyReply }
        return result
    }

    /// One prompt, no tools, no history: used by the card rewriter.
    func complete(prompt: String, system: String) async throws -> String {
        try await run(prompt: prompt, system: system, tools: NoTools())
    }

    private final class NoTools: AIToolRunning {
        let tools: [AIToolSpec] = []
        func call(name: String, argumentsJSON: String) async -> AIToolResult {
            AIToolResult(text: "No tools available.", isError: true)
        }
    }

    /// Tools are offered only when a runner exists, the setting is on and it has something to offer.
    private func activeToolSpecs() -> [AIToolSpec] {
        guard let tools, settings.preferences.aiTools.assistantEnabled else { return [] }
        return tools.tools
    }

    /// The request loop. Without tools it is one request, as before. With tools: ask, run the calls the
    /// model made, ask again, up to `maxToolRounds` requests.
    private func run(config: AssistantRequestConfig, token: String?, messages: [OpenAIWire.WireMessage],
                     specs: [AIToolSpec], runner tools: (any AIToolRunning)?, maxRounds: Int = OpenAICompatibleClient.maxToolRounds, recordsChat: Bool = true,
                     into continuation: AsyncThrowingStream<String, Error>.Continuation) async throws {
        var messages = messages
        var specs = specs
        for round in 0..<(specs.isEmpty ? 1 : maxRounds) {
            try Task.checkCancellation()
            let turn: OpenAIWire.Turn
            do {
                turn = try await perform(config: config, token: token, messages: messages, specs: specs, into: continuation)
            } catch AssistantError.http(let status, let message)
                        where status == 400 && message.contains("reasoning_effort") && reasoningEffort == nil && !specs.isEmpty {
                reasoningEffort = "none"
                turn = try await perform(config: config, token: token, messages: messages, specs: specs, into: continuation)
            } catch AssistantError.http(let status, let message) where status == 400 && round == 0 && !specs.isEmpty {
                // The server may not support tools: try once more as a plain chat, and say so: the model would
                // otherwise claim it has no tools without anyone knowing why.
                if recordsChat {
                    toolsRejected = "The server refused the request with \(specs.count) tools (HTTP 400: \(message)). "
                        + "This reply was written without tools."
                }
                specs = []
                turn = try await perform(config: config, token: token, messages: messages, specs: specs, into: continuation)
                if recordsChat { continuation.yield(Self.noToolsNotice) }
            }
            guard !turn.toolCalls.isEmpty, let tools, !specs.isEmpty else { return }

            messages.append(.assistantToolCalls(text: turn.text, calls: turn.toolCalls, raw: turn.raw))
            for call in turn.toolCalls {
                try Task.checkCancellation()
                let result = await tools.call(name: call.name, argumentsJSON: call.argumentsJSON)
                if recordsChat { chatSteps.append(.init(name: call.name, argumentsJSON: call.argumentsJSON, result: result.text,
                                       isError: result.isError, blocked: false)) }
                messages.append(.tool(callID: call.id, content: result.isError ? "Error: \(result.text)" : result.text))
            }
        }
        if !specs.isEmpty { continuation.yield(Self.toolLimitNotice) }
    }

    /// One request. Text is yielded as it arrives; the tool calls come back in the turn.
    private func perform(config: AssistantRequestConfig, token: String?, messages: [OpenAIWire.WireMessage],
                         specs: [AIToolSpec], into continuation: AsyncThrowingStream<String, Error>.Continuation) async throws -> OpenAIWire.Turn {
        if config.useResponses && responsesFallback == nil {
            do {
                return try await performResponses(config: config, token: token, messages: messages, specs: specs, into: continuation)
            } catch AssistantError.http(let status, let message) where [400, 404, 405, 422].contains(status) && !Self.hasToolResults(messages) {
                // Only the first request of a reply may fall back; a later one must show the server's own words.
                responsesFallback = "The Responses API refused the request (HTTP \(status): \(message)). Chat Completions is used instead."
            }
        }
        let request = try OpenAIWire.makeChatRequest(config: config, token: token, messages: messages, tools: specs,
                                                     reasoningEffort: specs.isEmpty ? config.reasoningEffort
                                                                                   : (reasoningEffort ?? config.reasoningEffort))
        if config.stream {
            return try await stream(request, into: continuation)
        }
        let (data, response) = try await session.data(for: request)
        try Self.check(response, body: data)
        let turn = try OpenAIWire.parseTurn(data)
        if turn.toolCalls.isEmpty || !turn.text.isEmpty { continuation.yield(turn.text) }
        return turn
    }

    private static func hasToolResults(_ messages: [OpenAIWire.WireMessage]) -> Bool {
        messages.contains { if case .tool = $0 { true } else { false } }
    }

    private func performResponses(config: AssistantRequestConfig, token: String?, messages: [OpenAIWire.WireMessage],
                                  specs: [AIToolSpec], into continuation: AsyncThrowingStream<String, Error>.Continuation) async throws -> OpenAIWire.Turn {
        let request = try OpenAIWire.makeResponsesRequest(config: config, token: token, messages: messages, tools: specs)
        if !config.stream {
            let (data, response) = try await session.data(for: request)
            try Self.check(response, body: data)
            let turn = try OpenAIWire.parseResponsesTurn(data)
            if turn.toolCalls.isEmpty || !turn.text.isEmpty { continuation.yield(turn.text) }
            return turn
        }
        var text = ""
        var finished: OpenAIWire.Turn?
        lines: for try await line in try await openStream(request).lines {
            switch OpenAIWire.parseResponsesStreamLine(line) {
            case .delta(let chunk):
                text += chunk
                continuation.yield(chunk)
            case .completed(let turn):
                finished = turn
                break lines
            case .failed(let message):
                throw AssistantError.http(status: 500, message: message)
            case .ignore:
                continue
            }
        }
        guard let finished else {
            if text.isEmpty { throw AssistantError.badResponse }
            return OpenAIWire.Turn(text: text, toolCalls: [])
        }
        return OpenAIWire.Turn(text: text, toolCalls: finished.toolCalls, raw: finished.raw)
    }

    /// Opens an event stream; a non-2xx answer becomes the server's own error.
    private func openStream(_ request: URLRequest) async throws -> URLSession.AsyncBytes {
        let (bytes, response) = try await session.bytes(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            var body = Data()
            for try await byte in bytes {
                body.append(byte)
                if body.count >= 4096 { break }
            }
            throw OpenAIWire.httpError(status: http.statusCode, body: body)
        }
        return bytes
    }

    private func stream(_ request: URLRequest, into continuation: AsyncThrowingStream<String, Error>.Continuation) async throws -> OpenAIWire.Turn {
        let bytes = try await openStream(request)
        var text = ""
        var accumulator = OpenAIWire.ToolCallAccumulator()
        lines: for try await line in bytes.lines {
            for event in OpenAIWire.parseStreamEvents(line) {
                switch event {
                case .delta(let chunk):
                    text += chunk
                    continuation.yield(chunk)
                case .toolCallDelta:
                    accumulator.add(event)
                case .done: break lines
                case .ignore: continue
                }
            }
        }
        return OpenAIWire.Turn(text: text, toolCalls: accumulator.calls)
    }

    // MARK: ModelCatalogPort

    func availableModels() async throws -> [String] {
        do {
            let config = settings.assistantConfig
            let request = try OpenAIWire.makeModelsRequest(config: config, token: settings.token())
            let (data, response) = try await session.data(for: request)
            try Self.check(response, body: data)
            return try OpenAIWire.parseModels(data, chatOnly: config.onlyChatModels)
        } catch {
            throw Self.map(error)
        }
    }

    // MARK: Helpers

    /// One request, retried once after a short pause on a passing network problem (timeout, dropped
    /// connection). For the audio calls, where a blip shouldn't cost the user a whole phrase.
    static func dataWithRetry(_ session: URLSession, _ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: request)
        } catch let error as URLError where [.timedOut, .networkConnectionLost, .cannotConnectToHost, .dnsLookupFailed].contains(error.code) {
            try await Task.sleep(for: .milliseconds(500))
            return try await session.data(for: request)
        }
    }

    private static func check(_ response: URLResponse, body: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw AssistantError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw OpenAIWire.httpError(status: http.statusCode, body: body)
        }
    }

    private static func map(_ error: Error) -> Error {
        if error is AssistantError || error is CancellationError { return error }
        if let urlError = error as? URLError {
            return urlError.code == .cancelled ? CancellationError() : AssistantError.network(urlError.localizedDescription)
        }
        return error
    }
}
