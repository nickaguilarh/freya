import Foundation

/// Who the Slack token belongs to, as reported by Slack.
struct SlackWorkspace: Equatable, Sendable {
    var team: String
    var user: String
}

/// Port: sends messages to Slack. The adapter owns the HTTP details and the token.
@MainActor
protocol SlackPort: AnyObject {
    /// Validates the token and returns the workspace. Throws a readable error otherwise.
    func checkConnection() async throws -> SlackWorkspace
    /// Posts `text` (Slack mrkdwn) to a channel name (`#general`) or id (`C0123`).
    func postMessage(_ text: String, channel: String) async throws
}

/// In-memory Slack for tests and `--debug-*` runs: records messages, never touches the network.
@MainActor
final class InMemorySlack: SlackPort {
    private(set) var sent: [(text: String, channel: String)] = []
    var workspace = SlackWorkspace(team: "Debug", user: "freya")
    var failure: Error?

    init() {}

    func checkConnection() async throws -> SlackWorkspace {
        if let failure { throw failure }
        return workspace
    }

    func postMessage(_ text: String, channel: String) async throws {
        if let failure { throw failure }
        sent.append((text, channel))
    }
}
