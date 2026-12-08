import Foundation

/// A kanban board. A user can have several (Personal, Work, ...).
struct Board: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var title: String
    /// `#RRGGBB`, or `nil` for the default tint.
    var colorHex: String?
    /// Order among the siblings (boards with the same `parentID`), 0-based.
    var position: Int
    /// The board this one is nested under (`IDBi` > `id-backend`); `nil` for a top-level board.
    var parentID: UUID?
    var createdAt: Date
    var updatedAt: Date

    init(id: UUID, title: String, colorHex: String?, position: Int, parentID: UUID? = nil, createdAt: Date, updatedAt: Date) {
        self.id = id
        self.title = title
        self.colorHex = colorHex
        self.position = position
        self.parentID = parentID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// Old saved data has no `parentID`: it loads as a top-level board.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        title = try values.decode(String.self, forKey: .title)
        colorHex = try values.decodeIfPresent(String.self, forKey: .colorHex)
        position = try values.decodeIfPresent(Int.self, forKey: .position) ?? 0
        parentID = try values.decodeIfPresent(UUID.self, forKey: .parentID)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        updatedAt = try values.decode(Date.self, forKey: .updatedAt)
    }
}

/// A column of the kanban board. Users add, rename, recolor, reorder and delete them.
struct BoardColumn: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var boardID: UUID
    var title: String
    /// `#RRGGBB`, or `nil` for the default tint.
    var colorHex: String?
    /// Left-to-right order, 0-based.
    var position: Int
    /// Cards that land here count as finished.
    var isDone: Bool
    /// Soft limit of cards; `nil` means no limit.
    var wipLimit: Int?
    var createdAt: Date
    var updatedAt: Date
}

/// A card on the board. `position` is its 0-based order inside its column.
struct BoardCard: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var columnID: UUID
    var title: String
    var notes: String
    /// 0 none, 1 low, 2 medium, 3 high.
    var priority: Int
    var dueDate: Date?
    var labels: [String]
    var position: Int
    var createdAt: Date
    var updatedAt: Date
}

/// Port: persistence of the kanban board. Separate from `WorkStore` (interfaces stay small).
protocol BoardStore: AnyObject, Sendable {
    /// Ordered by `position` (positions are per parent, see `Board.parentID`).
    func boards() async throws -> [Board]
    func save(_ board: Board) async throws
    /// Also deletes the board's columns and their cards. Sub-boards are not touched: `BoardSession` deletes them one by one.
    func deleteBoard(id: UUID) async throws

    /// All boards' columns, ordered by `boardID`, then `position`.
    func columns() async throws -> [BoardColumn]
    func save(_ column: BoardColumn) async throws
    /// Also deletes the column's cards.
    func deleteColumn(id: UUID) async throws

    /// Ordered by `columnID`, then `position`.
    func cards() async throws -> [BoardCard]
    func save(_ card: BoardCard) async throws
    func deleteCard(id: UUID) async throws
}

/// In-memory board for tests and `--debug-*` runs.
final class InMemoryBoardStore: BoardStore, @unchecked Sendable {
    private let lock = NSLock()
    private var boardsByID: [UUID: Board] = [:]
    private var columnsByID: [UUID: BoardColumn] = [:]
    private var cardsByID: [UUID: BoardCard] = [:]

    init() {}

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func boards() async throws -> [Board] {
        locked { boardsByID.values.sorted { ($0.position, $0.id.uuidString) < ($1.position, $1.id.uuidString) } }
    }

    func save(_ board: Board) async throws { locked { boardsByID[board.id] = board } }

    func deleteBoard(id: UUID) async throws {
        locked {
            boardsByID[id] = nil
            let gone = Set(columnsByID.values.filter { $0.boardID == id }.map(\.id))
            columnsByID = columnsByID.filter { $0.value.boardID != id }
            cardsByID = cardsByID.filter { !gone.contains($0.value.columnID) }
        }
    }

    func columns() async throws -> [BoardColumn] {
        locked {
            columnsByID.values.sorted {
                ($0.boardID.uuidString, $0.position, $0.id.uuidString) < ($1.boardID.uuidString, $1.position, $1.id.uuidString)
            }
        }
    }

    func save(_ column: BoardColumn) async throws { locked { columnsByID[column.id] = column } }

    func deleteColumn(id: UUID) async throws {
        locked {
            columnsByID[id] = nil
            cardsByID = cardsByID.filter { $0.value.columnID != id }
        }
    }

    func cards() async throws -> [BoardCard] {
        locked {
            cardsByID.values.sorted {
                ($0.columnID.uuidString, $0.position, $0.id.uuidString) < ($1.columnID.uuidString, $1.position, $1.id.uuidString)
            }
        }
    }

    func save(_ card: BoardCard) async throws { locked { cardsByID[card.id] = card } }
    func deleteCard(id: UUID) async throws { locked { cardsByID[id] = nil } }
}
