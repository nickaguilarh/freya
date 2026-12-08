import Foundation

/// Adapter: posts to Slack through its Web API, using only `URLSession`.
/// Reads the token on every call, so changes apply immediately. The token is never logged.
@MainActor
final class SlackWebAPIClient: SlackPort {
    private let settings: AppSettings
    private let session: URLSession

    init(settings: AppSettings, session: URLSession? = nil) {
        self.settings = settings
        self.session = session ?? Self.makeSession()
    }

    /// No cache and no cookies. Short timeouts, so a hung request never leaves the UI waiting.
    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }

    // MARK: SlackPort

    func checkConnection() async throws -> SlackWorkspace {
        do {
            let request = try SlackWire.makeAuthTestRequest(token: settings.slackToken())
            let data = try await send(request)
            return try SlackWire.parseAuthTest(data)
        } catch {
            throw Self.map(error)
        }
    }

    func postMessage(_ text: String, channel: String) async throws {
        do {
            let request = try SlackWire.makePostMessageRequest(token: settings.slackToken(), channel: channel, text: text)
            _ = try await send(request)
        } catch {
            throw Self.map(error)
        }
    }

    // MARK: Helpers

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SlackError.badResponse }
        try SlackWire.validate(status: http.statusCode,
                               retryAfter: http.value(forHTTPHeaderField: "Retry-After"),
                               body: data)
        return data
    }

    private static func map(_ error: Error) -> Error {
        if error is SlackError || error is CancellationError { return error }
        if let urlError = error as? URLError {
            return urlError.code == .cancelled ? CancellationError() : SlackError.network(urlError.localizedDescription)
        }
        return error
    }
}
