import Libsql
import XCTest

/// Checklist persistence (schema v5) against a temp local libSQL file. No network.
final class LibsqlChecklistTests: XCTestCase {
    private var directory: URL!
    private var path: URL { directory.appendingPathComponent("freya.db") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("freya-checklist-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_700_000_000 + seconds) }

    private func item(_ text: String, card: UUID, position: Int, done: Bool = false) -> ChecklistItem {
        ChecklistItem(id: UUID(), cardID: card, text: text, isDone: done, position: position, createdAt: date(1), updatedAt: date(2))
    }

    private func seedCard(_ store: LibsqlWorkStore) async throws -> (board: Board, column: BoardColumn, card: BoardCard) {
        let board = Board(id: UUID(), title: "B", colorHex: nil, position: 0, createdAt: date(0), updatedAt: date(0))
        let column = BoardColumn(id: UUID(), boardID: board.id, title: "C", colorHex: nil, position: 0, isDone: false,
                                 wipLimit: nil, createdAt: date(0), updatedAt: date(0))
        let card = BoardCard(id: UUID(), columnID: column.id, title: "T", notes: "", priority: 0, dueDate: nil, labels: [],
                             position: 0, createdAt: date(0), updatedAt: date(0))
        try await store.save(board)
        try await store.save(column)
        try await store.save(card)
        return (board, column, card)
    }

    func testMigratesAV4DatabaseAddingTheChecklistTable() async throws {
        let boardID = UUID()
        do {
            let connection = try Database(path.path).connect()
            for sql in [LibsqlSchema.v1, LibsqlSchema.v2, LibsqlSchema.v3, LibsqlSchema.v4] { try connection.executeBatch(sql) }
            _ = try connection.execute("""
                INSERT INTO boards (id, title, color_hex, position, created_at, updated_at, parent_id)
                VALUES ('\(boardID.uuidString)', 'Old', NULL, 0, '2023-11-14T22:13:20.000Z', '2023-11-14T22:13:20.000Z', NULL)
                """)
            _ = try connection.execute("PRAGMA user_version = 4")
        }
        let store = LibsqlWorkStore(path: path)
        let boards = try await store.boards()
        XCTAssertEqual(boards.map(\.id), [boardID])
        let items = try await store.checklistItems()
        XCTAssertTrue(items.isEmpty)

        let connection = try Database(path.path).connect()
        var version = -1
        for row in try connection.query("PRAGMA user_version") { version = try row.getInt(0) }
        XCTAssertEqual(version, 10)
        var indexes: [String] = []
        for row in try connection.query("SELECT name FROM sqlite_master WHERE type = 'index'") { indexes.append(try row.getString(0)) }
        XCTAssertTrue(indexes.contains("idx_checklist_items_card"), "got \(indexes)")
    }

    func testChecklistRoundTripsOrderedAndUpdates() async throws {
        let store = LibsqlWorkStore(path: path)
        let seeded = try await seedCard(store)
        let second = item("second", card: seeded.card.id, position: 1, done: true)
        let first = item("first", card: seeded.card.id, position: 0)
        try await store.save(second)
        try await store.save(first)
        var loaded = try await store.checklistItems()
        XCTAssertEqual(loaded, [first, second])

        var edited = first
        edited.text = "edited"
        edited.isDone = true
        edited.position = 2
        try await store.save(edited)
        loaded = try await store.checklistItems()
        XCTAssertEqual(loaded.map(\.text), ["second", "edited"])
        XCTAssertEqual(loaded.last?.isDone, true)

        try await store.deleteChecklistItem(id: second.id)
        loaded = try await store.checklistItems()
        XCTAssertEqual(loaded.map(\.id), [first.id])
        try await store.deleteChecklistItems(cardID: seeded.card.id)
        let empty = try await store.checklistItems()
        XCTAssertTrue(empty.isEmpty)
    }

    func testDeletingACardRemovesOnlyItsItems() async throws {
        let store = LibsqlWorkStore(path: path)
        let seeded = try await seedCard(store)
        let other = BoardCard(id: UUID(), columnID: seeded.column.id, title: "O", notes: "", priority: 0, dueDate: nil,
                              labels: [], position: 1, createdAt: date(0), updatedAt: date(0))
        try await store.save(other)
        try await store.save(item("a", card: seeded.card.id, position: 0))
        let kept = item("b", card: other.id, position: 0)
        try await store.save(kept)
        try await store.deleteCard(id: seeded.card.id)
        let remaining = try await store.checklistItems()
        XCTAssertEqual(remaining, [kept])
    }

    func testDeletingAColumnRemovesItsCardsItems() async throws {
        let store = LibsqlWorkStore(path: path)
        let seeded = try await seedCard(store)
        try await store.save(item("a", card: seeded.card.id, position: 0))
        try await store.deleteColumn(id: seeded.column.id)
        let remaining = try await store.checklistItems()
        XCTAssertTrue(remaining.isEmpty)
    }

    func testDeletingABoardRemovesItsItemsButNotOthers() async throws {
        let store = LibsqlWorkStore(path: path)
        let doomed = try await seedCard(store)
        let survivor = try await seedCard(store)
        try await store.save(item("a", card: doomed.card.id, position: 0))
        let kept = item("b", card: survivor.card.id, position: 0)
        try await store.save(kept)
        try await store.deleteBoard(id: doomed.board.id)
        let remaining = try await store.checklistItems()
        XCTAssertEqual(remaining, [kept])
    }
}
