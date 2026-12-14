import Foundation

/// One thing that happened to a card. Append-only: events outlive the card, so metrics (cycle time, throughput,
/// priority changes) keep working after a card or column is deleted. Column names are copied in for that reason.
struct CardActivity: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
        case created, deleted
        /// Moved to another column. `from`/`to` are column titles; `toIsDone` tells if it finished the card.
        case moved
        case priority, title, notes, dueDate, labels
        case checklistAdded, checklistDone, checklistReopened, checklistRemoved
    }

    var id: UUID
    var cardID: UUID
    var boardID: UUID?
    var kind: Kind
    /// Previous and new value as text, `nil` when not applicable.
    var from: String?
    var to: String?
    /// For `moved`: the destination column counts as done.
    var toIsDone: Bool
    var at: Date

    init(id: UUID = UUID(), cardID: UUID, boardID: UUID?, kind: Kind, from: String? = nil, to: String? = nil,
         toIsDone: Bool = false, at: Date) {
        self.id = id
        self.cardID = cardID
        self.boardID = boardID
        self.kind = kind
        self.from = from
        self.to = to
        self.toIsDone = toIsDone
        self.at = at
    }

    /// Short human text for the card's history.
    var summary: String {
        switch kind {
        case .created: return "Created"
        case .deleted: return "Deleted"
        case .moved: return "Moved \(from ?? "?") → \(to ?? "?")"
        case .priority: return "Priority \(from ?? "none") → \(to ?? "none")"
        case .title: return "Title changed"
        case .notes: return "Notes edited"
        case .dueDate: return "Due \(from ?? "none") → \(to ?? "none")"
        case .labels: return "Labels changed"
        case .checklistAdded: return "Added “\(to ?? "")”"
        case .checklistDone: return "Done “\(to ?? "")”"
        case .checklistReopened: return "Reopened “\(to ?? "")”"
        case .checklistRemoved: return "Removed “\(from ?? "")”"
        }
    }
}

/// Port: the audit trail of the cards. Separate from `BoardStore` (interfaces stay small).
protocol CardActivityStore: AnyObject, Sendable {
    func record(_ events: [CardActivity]) async throws
    /// Newest first.
    func activity(cardID: UUID, limit: Int) async throws -> [CardActivity]
    /// Every event at or after `date`, oldest first. The input for metrics.
    func activity(since date: Date) async throws -> [CardActivity]
}

/// In-memory trail for tests and `--debug-*` runs.
final class InMemoryCardActivityStore: CardActivityStore, @unchecked Sendable {
    private let lock = NSLock()
    private var events: [CardActivity] = []

    init() {}

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func record(_ new: [CardActivity]) async throws { locked { events.append(contentsOf: new) } }

    func activity(cardID: UUID, limit: Int) async throws -> [CardActivity] {
        locked { Array(events.filter { $0.cardID == cardID }.sorted { $0.at > $1.at }.prefix(limit)) }
    }

    func activity(since date: Date) async throws -> [CardActivity] {
        locked { events.filter { $0.at >= date }.sorted { $0.at < $1.at } }
    }
}
