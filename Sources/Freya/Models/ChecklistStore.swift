import Foundation

/// One step of a card's checklist. The card's progress is the share of done items.
struct ChecklistItem: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var cardID: UUID
    var text: String
    var isDone: Bool
    /// Order inside the card, 0-based.
    var position: Int
    var createdAt: Date
    var updatedAt: Date
}

/// Port: persistence of checklist items. Separate from `BoardStore` (interfaces stay small).
protocol ChecklistStore: AnyObject, Sendable {
    /// Ordered by `cardID`, then `position`.
    func checklistItems() async throws -> [ChecklistItem]
    func save(_ item: ChecklistItem) async throws
    func deleteChecklistItem(id: UUID) async throws
    /// Deletes every item of a card (used when the card is deleted).
    func deleteChecklistItems(cardID: UUID) async throws
}

/// In-memory checklist for tests and `--debug-*` runs.
final class InMemoryChecklistStore: ChecklistStore, @unchecked Sendable {
    private let lock = NSLock()
    private var itemsByID: [UUID: ChecklistItem] = [:]

    init() {}

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func checklistItems() async throws -> [ChecklistItem] {
        locked {
            itemsByID.values.sorted {
                ($0.cardID.uuidString, $0.position, $0.id.uuidString) < ($1.cardID.uuidString, $1.position, $1.id.uuidString)
            }
        }
    }

    func save(_ item: ChecklistItem) async throws { locked { itemsByID[item.id] = item } }
    func deleteChecklistItem(id: UUID) async throws { locked { itemsByID[id] = nil } }
    func deleteChecklistItems(cardID: UUID) async throws { locked { itemsByID = itemsByID.filter { $0.value.cardID != cardID } } }
}
