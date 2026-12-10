import Libsql
import XCTest

/// Board and chat-history persistence (schema v4) against a temp local libSQL file. No network.
final class LibsqlBoardHistoryTests: XCTestCase {
    private var directory: URL!
    private var path: URL { directory.appendingPathComponent("nested/freya.db") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("freya-board-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_700_000_000 + seconds) }

    private let boardID = UUID()

    private func board(_ title: String, position: Int, color: String? = nil) -> Board {
        Board(id: UUID(), title: title, colorHex: color, position: position, createdAt: date(0), updatedAt: date(0))
    }

    private func column(_ title: String, position: Int, isDone: Bool = false, color: String? = nil, limit: Int? = nil,
                        board: UUID? = nil) -> BoardColumn {
        BoardColumn(id: UUID(), boardID: board ?? boardID, title: title, colorHex: color, position: position, isDone: isDone, wipLimit: limit,
                    createdAt: date(0), updatedAt: date(0))
    }

    private func card(_ title: String, in column: BoardColumn, position: Int, labels: [String] = [], due: Date? = nil) -> BoardCard {
        BoardCard(id: UUID(), columnID: column.id, title: title, notes: "n", priority: 2, dueDate: due, labels: labels,
                  position: position, createdAt: date(1), updatedAt: date(1))
    }

    private func userVersion(_ connection: Connection) throws -> Int {
        var version = -1
        for row in try connection.query("PRAGMA user_version") { version = try row.getInt(0) }
        return version
    }

    // MARK: - Migration

    func testMigratesAV1DatabaseKeepingItsData() async throws {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        let taskID = UUID()
        do {
            let connection = try Database(path.path).connect()
            try connection.executeBatch("""
                CREATE TABLE tasks (id TEXT PRIMARY KEY, title TEXT NOT NULL, notes TEXT NOT NULL, status TEXT NOT NULL,
                    priority INTEGER NOT NULL, due_date TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
                CREATE TABLE work_entries (id TEXT PRIMARY KEY, started_at TEXT NOT NULL, ended_at TEXT, project TEXT NOT NULL,
                    summary TEXT NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
                CREATE TABLE cron_jobs (id TEXT PRIMARY KEY, name TEXT NOT NULL, expression TEXT NOT NULL,
                    action_kind TEXT NOT NULL, payload TEXT NOT NULL, enabled INTEGER NOT NULL, last_run_at TEXT,
                    created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
                INSERT INTO tasks VALUES ('\(taskID.uuidString)', 'old task', 'kept', 'todo', 3, NULL,
                    '2023-11-14T22:13:20.000Z', '2023-11-14T22:13:20.000Z');
                PRAGMA user_version = 1;
                """)
        }

        let store = LibsqlWorkStore(path: path)
        let tasks = try await store.tasks()
        XCTAssertEqual(tasks.map(\.id), [taskID])
        XCTAssertEqual(tasks.first?.title, "old task")

        let todo = column("To Do", position: 0)
        try await store.save(todo)
        let columns = try await store.columns()
        XCTAssertEqual(columns, [todo])

        let connection = try Database(path.path).connect()
        XCTAssertEqual(try userVersion(connection), 10)
        var tables: [String] = []
        for row in try connection.query("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name") {
            tables.append(try row.getString(0))
        }
        XCTAssertTrue(["board_cards", "board_columns", "boards", "chat_messages", "conversations"].allSatisfy(tables.contains), "got \(tables)")
    }

    func testFreshDatabaseIsAtLatestSchema() async throws {
        XCTAssertEqual(LibsqlWorkStore.schemaVersion, 10)
        let store = LibsqlWorkStore(path: path)
        try await store.checkConnection()
        let connection = try Database(path.path).connect()
        XCTAssertEqual(try userVersion(connection), 10)
        let boards = try await store.boards()
        XCTAssertTrue(boards.isEmpty, "nothing is seeded by the store")
    }

    /// A v2 file as the previous release wrote it: columns and cards without boards.
    private func makeV2Database(columnIDs: [UUID], cardID: UUID?) throws {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        let connection = try Database(path.path).connect()
        try connection.executeBatch("""
            CREATE TABLE board_columns (id TEXT PRIMARY KEY, title TEXT NOT NULL, color_hex TEXT, position INTEGER NOT NULL,
                is_done INTEGER NOT NULL, wip_limit INTEGER, created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
            CREATE TABLE board_cards (id TEXT PRIMARY KEY, column_id TEXT NOT NULL, title TEXT NOT NULL, notes TEXT NOT NULL,
                priority INTEGER NOT NULL, due_date TEXT, labels TEXT NOT NULL, position INTEGER NOT NULL,
                created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
            CREATE TABLE tasks (id TEXT PRIMARY KEY, title TEXT NOT NULL, notes TEXT NOT NULL, status TEXT NOT NULL,
                priority INTEGER NOT NULL, due_date TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
            CREATE TABLE work_entries (id TEXT PRIMARY KEY, started_at TEXT NOT NULL, ended_at TEXT, project TEXT NOT NULL,
                summary TEXT NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
            CREATE TABLE cron_jobs (id TEXT PRIMARY KEY, name TEXT NOT NULL, expression TEXT NOT NULL,
                action_kind TEXT NOT NULL, payload TEXT NOT NULL, enabled INTEGER NOT NULL, last_run_at TEXT,
                created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
            CREATE TABLE conversations (id TEXT PRIMARY KEY, title TEXT NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
            CREATE TABLE chat_messages (id TEXT PRIMARY KEY, conversation_id TEXT NOT NULL, role TEXT NOT NULL,
                body TEXT NOT NULL, created_at TEXT NOT NULL);
            """)
        for (index, id) in columnIDs.enumerated() {
            _ = try connection.execute("""
                INSERT INTO board_columns VALUES ('\(id.uuidString)', 'Col \(index)', NULL, \(index), 0, NULL,
                    '2023-11-14T22:13:20.000Z', '2023-11-14T22:13:20.000Z')
                """)
        }
        if let cardID, let first = columnIDs.first {
            _ = try connection.execute("""
                INSERT INTO board_cards VALUES ('\(cardID.uuidString)', '\(first.uuidString)', 'old card', 'n', 1, NULL, '[]', 0,
                    '2023-11-14T22:13:20.000Z', '2023-11-14T22:13:20.000Z')
                """)
        }
        _ = try connection.execute("PRAGMA user_version = 2")
    }

    func testMigratesAV2DatabaseIntoADefaultBoard() async throws {
        let columnIDs = [UUID(), UUID()]
        let cardID = UUID()
        try makeV2Database(columnIDs: columnIDs, cardID: cardID)

        let store = LibsqlWorkStore(path: path)
        let boards = try await store.boards()
        XCTAssertEqual(boards.count, 1)
        XCTAssertEqual(boards.first?.title, "Personal")
        XCTAssertEqual(boards.first?.position, 0)
        XCTAssertNil(boards.first?.colorHex)

        let columns = try await store.columns()
        XCTAssertEqual(Set(columns.map(\.id)), Set(columnIDs))
        XCTAssertTrue(columns.allSatisfy { $0.boardID == boards.first?.id })
        XCTAssertEqual(columns.map(\.position), [0, 1])
        let cards = try await store.cards()
        XCTAssertEqual(cards.map(\.id), [cardID], "cards survive untouched")

        let connection = try Database(path.path).connect()
        XCTAssertEqual(try userVersion(connection), 10)
    }

    func testMigratingAV2DatabaseWithoutColumnsCreatesNoBoard() async throws {
        try makeV2Database(columnIDs: [], cardID: nil)
        let store = LibsqlWorkStore(path: path)
        let boards = try await store.boards()
        XCTAssertTrue(boards.isEmpty)
        let columns = try await store.columns()
        XCTAssertTrue(columns.isEmpty)
    }

    func testStillRefusesANewerDatabase() async throws {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        let connection = try Database(path.path).connect()
        _ = try connection.execute("PRAGMA user_version = 99")
        do {
            _ = try await LibsqlWorkStore(path: path).columns()
            XCTFail("expected a schema version error")
        } catch {
            XCTAssertTrue("\(error)".contains("v99"))
        }
    }

    // MARK: - Board

    func testBoardCRUDOrderingAndNullableColor() async throws {
        let store = LibsqlWorkStore(path: path)
        let work = board("Work \"quoted\"", position: 1, color: "#3366FF")
        var home = board("Home", position: 0)
        try await store.save(work)
        try await store.save(home)
        let loaded = try await store.boards()
        XCTAssertEqual(loaded, [home, work], "ordered by position; nil and non-nil color round-trip")

        home.title = "Personal"
        home.colorHex = "#00AA00"
        home.position = 2
        home.updatedAt = date(50)
        try await store.save(home)
        let updated = try await store.boards()
        XCTAssertEqual(updated, [work, home], "save is an upsert and reorders")

        home.colorHex = nil
        try await store.save(home)
        let cleared = try await store.boards()
        XCTAssertEqual(cleared.last, home)
    }

    func testColumnsKeepTheirBoardAndSortByBoardThenPosition() async throws {
        let store = LibsqlWorkStore(path: path)
        let first = board("A", position: 0)
        let second = board("B", position: 1)
        try await store.save(first)
        try await store.save(second)
        let a0 = column("a0", position: 0, board: first.id)
        let a1 = column("a1", position: 1, board: first.id)
        let b0 = column("b0", position: 0, board: second.id)
        for item in [b0, a1, a0] { try await store.save(item) }

        let loaded = try await store.columns()
        let expected = [a0, a1, b0].sorted { ($0.boardID.uuidString, $0.position) < ($1.boardID.uuidString, $1.position) }
        XCTAssertEqual(loaded, expected)
        XCTAssertEqual(loaded.filter { $0.boardID == first.id }, [a0, a1])
    }

    func testDeleteBoardCascadesToItsColumnsAndCardsOnly() async throws {
        let store = LibsqlWorkStore(path: path)
        let doomed = board("Doomed", position: 0)
        let kept = board("Kept", position: 1)
        try await store.save(doomed)
        try await store.save(kept)
        let doomedColumn = column("gone", position: 0, board: doomed.id)
        let keptColumn = column("stays", position: 0, board: kept.id)
        try await store.save(doomedColumn)
        try await store.save(keptColumn)
        try await store.save(card("gone 1", in: doomedColumn, position: 0))
        try await store.save(card("gone 2", in: doomedColumn, position: 1))
        let survivor = card("stays", in: keptColumn, position: 0)
        try await store.save(survivor)

        try await store.deleteBoard(id: doomed.id)

        let boards = try await store.boards()
        XCTAssertEqual(boards, [kept])
        let columns = try await store.columns()
        XCTAssertEqual(columns, [keptColumn])
        let cards = try await store.cards()
        XCTAssertEqual(cards, [survivor])
    }

    func testColumnCRUDOrderingAndNullableFields() async throws {
        let store = LibsqlWorkStore(path: path)
        let doing = column("Doing", position: 1, color: "#FF8800", limit: 3)
        var todo = column("To Do", position: 0)
        let done = column("Done", position: 2, isDone: true)
        try await store.save(doing)
        try await store.save(done)
        try await store.save(todo)
        let loaded = try await store.columns()
        XCTAssertEqual(loaded, [todo, doing, done], "ordered by position; nil and non-nil color and limit round-trip")

        todo.title = "Backlog"
        todo.colorHex = "#00AA00"
        todo.wipLimit = 5
        todo.position = 3
        todo.updatedAt = date(50)
        try await store.save(todo)
        let updated = try await store.columns()
        XCTAssertEqual(updated, [doing, done, todo], "save is an upsert and reorders")

        todo.colorHex = nil
        todo.wipLimit = nil
        try await store.save(todo)
        let cleared = try await store.columns()
        XCTAssertEqual(cleared.last, todo, "optionals can be cleared back to NULL")
    }

    func testCardCRUDOrderingAndLabels() async throws {
        let store = LibsqlWorkStore(path: path)
        let first = column("A", position: 0)
        let second = column("B", position: 1)
        try await store.save(first)
        try await store.save(second)

        let a1 = card("a1", in: first, position: 0, labels: ["bug", "urgent \"x\""], due: date(86_400))
        let a2 = card("a2", in: first, position: 1)
        let b1 = card("b1", in: second, position: 0, labels: ["ünï"])
        for item in [a2, b1, a1] { try await store.save(item) }

        let loaded = try await store.cards()
        let expected = [a1, a2, b1].sorted { ($0.columnID.uuidString, $0.position) < ($1.columnID.uuidString, $1.position) }
        XCTAssertEqual(loaded, expected, "ordered by column id, then position; labels and due date round-trip")

        var moved = a1
        moved.columnID = second.id
        moved.position = 1
        moved.labels = []
        moved.dueDate = nil
        moved.updatedAt = date(99)
        try await store.save(moved)
        let afterMove = try await store.cards()
        XCTAssertEqual(afterMove.count, 3, "save is an upsert")
        XCTAssertEqual(afterMove.filter { $0.columnID == second.id }, [b1, moved])

        try await store.deleteCard(id: a2.id)
        let remaining = try await store.cards()
        XCTAssertEqual(Set(remaining.map(\.id)), [b1.id, moved.id])
    }

    func testDeleteColumnRemovesOnlyItsCards() async throws {
        let store = LibsqlWorkStore(path: path)
        let doomed = column("Doomed", position: 0)
        let kept = column("Kept", position: 1)
        try await store.save(doomed)
        try await store.save(kept)
        try await store.save(card("gone 1", in: doomed, position: 0))
        try await store.save(card("gone 2", in: doomed, position: 1))
        let survivor = card("stays", in: kept, position: 0)
        try await store.save(survivor)

        try await store.deleteColumn(id: doomed.id)

        let columns = try await store.columns()
        XCTAssertEqual(columns, [kept])
        let cards = try await store.cards()
        XCTAssertEqual(cards, [survivor])
    }

    func testBoardSurvivesReopening() async throws {
        let todo = column("To Do", position: 0)
        let item = card("persist", in: todo, position: 0, labels: ["x"])
        let store = LibsqlWorkStore(path: path)
        try await store.save(todo)
        try await store.save(item)

        let reopened = LibsqlWorkStore(path: path)
        let columns = try await reopened.columns()
        let cards = try await reopened.cards()
        XCTAssertEqual(columns, [todo])
        XCTAssertEqual(cards, [item])
    }

    // MARK: - Chat history

    private func conversation(_ title: String, updated: TimeInterval) -> ConversationRecord {
        ConversationRecord(id: UUID(), title: title, createdAt: date(0), updatedAt: date(updated))
    }

    private func message(_ text: String, in record: ConversationRecord, role: String = "user", at seconds: TimeInterval) -> StoredMessage {
        StoredMessage(id: UUID(), conversationID: record.id, role: role, text: text, createdAt: date(seconds))
    }

    func testConversationCRUDNewestFirst() async throws {
        let store = LibsqlWorkStore(path: path)
        var older = conversation("older", updated: 10)
        let newer = conversation("it's \"quoted\"; DROP TABLE conversations", updated: 20)
        try await store.save(older)
        try await store.save(newer)
        let loaded = try await store.conversations()
        XCTAssertEqual(loaded, [newer, older])

        older.title = "renamed"
        older.updatedAt = date(30)
        try await store.save(older)
        let updated = try await store.conversations()
        XCTAssertEqual(updated, [older, newer], "save is an upsert and bumps the order")
    }

    func testMessagesAreOldestFirstAndScopedToTheirConversation() async throws {
        let store = LibsqlWorkStore(path: path)
        let chat = conversation("chat", updated: 5)
        let other = conversation("other", updated: 6)
        try await store.save(chat)
        try await store.save(other)

        let reply = message("hello\nmultiline", in: chat, role: "assistant", at: 2)
        let question = message("hi", in: chat, at: 1)
        let failure = message("boom", in: chat, role: "error", at: 3)
        let unrelated = message("elsewhere", in: other, at: 1)
        for item in [reply, unrelated, failure, question] { try await store.save(item) }

        let loaded = try await store.messages(conversationID: chat.id)
        XCTAssertEqual(loaded, [question, reply, failure])
        let others = try await store.messages(conversationID: other.id)
        XCTAssertEqual(others, [unrelated])
    }

    func testTheHiddenContextOfAMessageIsPersisted() async throws {
        let store = LibsqlWorkStore(path: path)
        let chat = conversation("chat", updated: 5)
        try await store.save(chat)
        var reply = message("Daily draft", in: chat, role: "assistant", at: 1)
        reply.context = "Called slack__read_channel with {\"channel_id\":\"C1\"}"
        try await store.save(reply)
        let plain = message("thanks", in: chat, at: 2)
        try await store.save(plain)

        let loaded = try await store.messages(conversationID: chat.id)
        XCTAssertEqual(loaded.first?.context, reply.context)
        XCTAssertNil(loaded.last?.context)
    }

    func testDeleteConversationRemovesOnlyItsMessages() async throws {
        let store = LibsqlWorkStore(path: path)
        let doomed = conversation("doomed", updated: 1)
        let kept = conversation("kept", updated: 2)
        try await store.save(doomed)
        try await store.save(kept)
        try await store.save(message("gone", in: doomed, at: 1))
        try await store.save(message("gone too", in: doomed, role: "assistant", at: 2))
        let survivor = message("stays", in: kept, at: 1)
        try await store.save(survivor)

        try await store.deleteConversation(id: doomed.id)

        let conversations = try await store.conversations()
        XCTAssertEqual(conversations, [kept])
        let gone = try await store.messages(conversationID: doomed.id)
        XCTAssertTrue(gone.isEmpty)
        let remaining = try await store.messages(conversationID: kept.id)
        XCTAssertEqual(remaining, [survivor])
    }

    // MARK: - Sub-boards (v4)

    /// A v3 file as the previous release wrote it: boards without `parent_id`.
    private func makeV3Database(boardID: UUID) throws {
        try makeV2Database(columnIDs: [], cardID: nil)
        let connection = try Database(path.path).connect()
        try connection.executeBatch(LibsqlSchema.v3)
        _ = try connection.execute("""
            INSERT INTO boards (id, title, color_hex, position, created_at, updated_at)
            VALUES ('\(boardID.uuidString)', 'Old', NULL, 0, '2023-11-14T22:13:20.000Z', '2023-11-14T22:13:20.000Z')
            """)
        _ = try connection.execute("PRAGMA user_version = 3")
    }

    func testMigratesAV3DatabaseAddingParentIDAndKeepingBoards() async throws {
        let oldID = UUID()
        try makeV3Database(boardID: oldID)

        let store = LibsqlWorkStore(path: path)
        let boards = try await store.boards()
        XCTAssertEqual(boards.map(\.id), [oldID])
        XCTAssertEqual(boards.first?.title, "Old")
        XCTAssertNil(boards.first?.parentID, "existing boards stay top-level")

        let child = Board(id: UUID(), title: "child", colorHex: nil, position: 0, parentID: oldID, createdAt: date(0), updatedAt: date(0))
        try await store.save(child)
        let connection = try Database(path.path).connect()
        XCTAssertEqual(try userVersion(connection), 10)
        let reopened = try await LibsqlWorkStore(path: path).boards()
        XCTAssertEqual(reopened.first { $0.id == child.id }?.parentID, oldID)
    }

    func testParentIDRoundTripsAndCanBeCleared() async throws {
        let store = LibsqlWorkStore(path: path)
        let parent = board("IDBi", position: 0)
        var child = Board(id: UUID(), title: "id-backend", colorHex: nil, position: 0, parentID: parent.id,
                          createdAt: date(0), updatedAt: date(0))
        try await store.save(parent)
        try await store.save(child)
        var loaded = try await store.boards()
        XCTAssertEqual(loaded.first { $0.id == child.id }?.parentID, parent.id)
        XCTAssertNil(loaded.first { $0.id == parent.id }?.parentID)

        child.parentID = nil
        try await store.save(child)
        loaded = try await store.boards()
        XCTAssertNil(loaded.first { $0.id == child.id }?.parentID)
    }

    func testBoardDecodesWithoutParentID() throws {
        let json = #"{"id":"\#(UUID().uuidString)","title":"Old","position":2,"createdAt":0,"updatedAt":0}"#
        let decoded = try JSONDecoder().decode(Board.self, from: Data(json.utf8))
        XCTAssertNil(decoded.parentID)
        XCTAssertEqual(decoded.position, 2)
    }
}
