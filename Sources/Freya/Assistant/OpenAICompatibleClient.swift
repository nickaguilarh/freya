import Foundation

/// Adapter: talks to OpenAI, or to any OpenAI-compatible server, using only `URLSession`.
/// Reads the settings and the token on every call, so changes apply immediately.
@MainActor
final class OpenAICompatibleClient: AssistantPort, ModelCatalogPort {
    private let settings: AppSettings
    private let session: URLSession

    init(settings: AppSettings, session: URLSession? = nil) {
        self.settings = settings
        self.session = session ?? Self.makeSession()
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

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try OpenAIWire.makeChatRequest(config: config, token: token, history: history)
                    if config.stream {
                        try await self.stream(request, into: continuation)
                    } else {
                        let (data, response) = try await self.session.data(for: request)
                        try Self.check(response, body: data)
                        continuation.yield(try OpenAIWire.parseCompletion(data))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Self.map(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func stream(_ request: URLRequest, into continuation: AsyncThrowingStream<String, Error>.Continuation) async throws {
        let (bytes, response) = try await session.bytes(for: request)

        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            var body = Data()
            for try await byte in bytes {
                body.append(byte)
                if body.count >= 4096 { break }
            }
            throw OpenAIWire.httpError(status: http.statusCode, body: body)
        }

        for try await line in bytes.lines {
            switch OpenAIWire.parseStreamLine(line) {
            case .delta(let text): continuation.yield(text)
            case .done: return
            case .ignore: continue
            }
        }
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
