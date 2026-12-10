import Foundation
import Observation

/// Use case: share a card or a board summary to the configured Slack channel.
@Observable
@MainActor
final class SlackShareSession {
    enum Status: Equatable {
        case idle, sending, sent(String), failed(String)
    }

    private(set) var status = Status.idle

    @ObservationIgnored private let slack: any SlackPort
    @ObservationIgnored private let channel: () -> String?
    @ObservationIgnored private let isEnabled: () -> Bool

    init(slack: any SlackPort, channel: @escaping () -> String?, isEnabled: @escaping () -> Bool) {
        self.slack = slack
        self.channel = channel
        self.isEnabled = isEnabled
    }

    func shareCard(_ card: BoardCard, board: Board, column: BoardColumn) async {
        await send(SlackMessageFormatter.card(card, board: board, column: column))
    }

    func shareBoardSummary(board: Board, columns: [BoardColumn], cards: [BoardCard]) async {
        await send(SlackMessageFormatter.boardSummary(board: board, columns: columns, cards: cards))
    }

    func clearStatus() { status = .idle }

    private func send(_ text: String) async {
        guard status != .sending else { return }
        guard isEnabled() else { return status = .failed("Connect the Slack MCP server in Integrations first.") }
        let target = channel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !target.isEmpty else { return status = .failed("Set a Slack channel in Integrations first.") }
        status = .sending
        do {
            try await slack.postMessage(text, channel: target)
            status = .sent("Sent to \(target)")
        } catch {
            status = .failed(error.localizedDescription)
        }
    }
}
