// swiftlint:disable file_length
import XCTest

@MainActor
final class BoardSessionTests: XCTestCase {
    private struct Failure: Error, LocalizedError {
        var errorDescription: String? { "store down" }
    }

    /// Wraps an in-memory store and fails writes once `failing` is set.
    private final class FlakyStore: BoardStore, @unchecked Sendable {
        let inner = InMemoryBoardStore()
        private let lock = NSLock()
        private var _failing = false
        var failing: Bool {
            get { lock.lock(); defer { lock.unlock() }; return _failing }
            set { lock.lock(); defer { lock.unlock() }; _failing = newValue }
        }

        private func check() throws { if failing { throw Failure() } }

        func boards() async throws -> [Board] { try await inner.boards() }
        func save(_ board: Board) async throws { try check(); try await inner.save(board) }
        func deleteBoard(id: UUID) async throws { try check(); try await inner.deleteBoard(id: id) }
        func columns() async throws -> [BoardColumn] { try await inner.columns() }
        func save(_ column: BoardColumn) async throws { try check(); try await inner.save(column) }
        func deleteColumn(id: UUID) async throws { try check(); try await inner.deleteColumn(id: id) }
        func cards() async throws -> [BoardCard] { try await inner.cards() }
        func save(_ card: BoardCard) async throws { try check(); try await inner.save(card) }
        func deleteCard(id: UUID) async throws { try check(); try await inner.deleteCard(id: id) }
    }

    private func makeSession(_ store: any BoardStore = InMemoryBoardStore()) async -> BoardSession {
        let session = BoardSession(store: store)
        await session.load()
        return session
    }

    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        return calendar
    }()

    /// "Now" is Wednesday 2026-12-09 12:00 UTC; the week runs Mon 7 to Sun 13.
    private func date(day: Int, hour: Int = 10) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    private func makeFilterSession(_ store: any BoardStore = InMemoryBoardStore()) async -> BoardSession {
        let session = BoardSession(store: store, now: { self.date(day: 9, hour: 12) }, calendar: calendar)
        await session.load()
        return session
    }

    private func addCard(_ session: BoardSession, _ title: String, column: Int = 0,
                         due: Date? = nil, notes: String = "", labels: [String] = []) async throws {
        await session.addCard(title: title, to: session.columns[column].id)
        var card = try XCTUnwrap(session.cards.first { $0.title == title })
        card.dueDate = due
        card.notes = notes
        card.labels = labels
        await session.updateCard(card)
    }

    private func titles(_ session: BoardSession, _ column: BoardColumn) -> [String] {
        session.cards(in: column.id).map(\.title)
    }

    func testLoadSeedsDefaultColumnsAndPersistsThem() async throws {
        let store = InMemoryBoardStore()
        let session = await makeSession(store)
        XCTAssertTrue(session.isLoaded)
        XCTAssertEqual(session.boards.map(\.title), ["Personal"])
        XCTAssertEqual(session.selectedBoardID, session.boards.first?.id)
        XCTAssertEqual(session.columns.map(\.boardID), Array(repeating: session.boards[0].id, count: 3))
        XCTAssertEqual(session.columns.map(\.title), ["To Do", "Doing", "Done"])
        XCTAssertEqual(session.columns.map(\.isDone), [false, false, true])
        XCTAssertEqual(session.columns.map(\.position), [0, 1, 2])
        let stored = try await store.columns()
        XCTAssertEqual(stored.map(\.title), ["To Do", "Doing", "Done"])
        let storedBoards = try await store.boards()
        XCTAssertEqual(storedBoards.map(\.title), ["Personal"])
    }

    func testConcurrentLoadsSeedOnce() async throws {
        let store = InMemoryBoardStore()
        let session = await BoardSession(store: store)
        async let first: Void = session.load()
        async let second: Void = session.load()
        _ = await (first, second)
        let stored = try await store.columns()
        XCTAssertEqual(stored.map(\.title), ["To Do", "Doing", "Done"])
        XCTAssertEqual(session.columns.count, 3)
        let storedBoards = try await store.boards()
        XCTAssertEqual(storedBoards.count, 1)
    }

    func testLoadDoesNotReseedExistingBoard() async throws {
        let store = InMemoryBoardStore()
        let first = await makeSession(store)
        await first.addCard(title: "Keep", to: first.columns[0].id)
        let second = await makeSession(store)
        XCTAssertEqual(second.columns.count, 3)
        XCTAssertEqual(second.cards.map(\.title), ["Keep"])
    }

    func testAddCardTrimsAppendsAndIgnoresEmpty() async throws {
        let session = await makeSession()
        let todo = session.columns[0]
        await session.addCard(title: "  First  ", to: todo.id)
        await session.addCard(title: "Second", to: todo.id)
        await session.addCard(title: "   ", to: todo.id)
        XCTAssertEqual(titles(session, todo), ["First", "Second"])
        XCTAssertEqual(session.cards(in: todo.id).map(\.position), [0, 1])
    }

    func testUpdateCardPersistsEditsButKeepsPlacement() async throws {
        let store = InMemoryBoardStore()
        let session = await makeSession(store)
        let todo = session.columns[0]
        await session.addCard(title: "Task", to: todo.id)
        var card = try XCTUnwrap(session.cards.first)
        card.title = "Renamed"
        card.notes = "Notes"
        card.priority = 3
        card.labels = ["a"]
        card.columnID = session.columns[1].id
        await session.updateCard(card)
        let stored = try await store.cards()
        XCTAssertEqual(stored.first?.title, "Renamed")
        XCTAssertEqual(stored.first?.notes, "Notes")
        XCTAssertEqual(stored.first?.priority, 3)
        XCTAssertEqual(stored.first?.columnID, todo.id)
    }

    func testDeleteCardReindexesColumn() async throws {
        let store = InMemoryBoardStore()
        let session = await makeSession(store)
        let todo = session.columns[0]
        for name in ["A", "B", "C"] { await session.addCard(title: name, to: todo.id) }
        let first = try XCTUnwrap(session.cards(in: todo.id).first)
        await session.deleteCard(id: first.id)
        XCTAssertEqual(titles(session, todo), ["B", "C"])
        XCTAssertEqual(session.cards(in: todo.id).map(\.position), [0, 1])
        let stored = try await store.cards().sorted { $0.position < $1.position }
        XCTAssertEqual(stored.map(\.position), [0, 1])
    }

    func testMoveCardWithinColumn() async throws {
        let session = await makeSession()
        let todo = session.columns[0]
        for name in ["A", "B", "C"] { await session.addCard(title: name, to: todo.id) }
        let a = try XCTUnwrap(session.cards(in: todo.id).first)
        await session.moveCard(id: a.id, to: todo.id, at: 2)
        XCTAssertEqual(titles(session, todo), ["B", "C", "A"])
        XCTAssertEqual(session.cards(in: todo.id).map(\.position), [0, 1, 2])
    }

    func testMoveCardAcrossColumnsReindexesBoth() async throws {
        let store = InMemoryBoardStore()
        let session = await makeSession(store)
        let todo = session.columns[0]
        let doing = session.columns[1]
        for name in ["A", "B", "C"] { await session.addCard(title: name, to: todo.id) }
        for name in ["X", "Y"] { await session.addCard(title: name, to: doing.id) }
        let b = try XCTUnwrap(session.cards(in: todo.id).first { $0.title == "B" })
        await session.moveCard(id: b.id, to: doing.id, at: 1)
        XCTAssertEqual(titles(session, todo), ["A", "C"])
        XCTAssertEqual(session.cards(in: todo.id).map(\.position), [0, 1])
        XCTAssertEqual(titles(session, doing), ["X", "B", "Y"])
        XCTAssertEqual(session.cards(in: doing.id).map(\.position), [0, 1, 2])
        let stored = try await store.cards()
        XCTAssertEqual(stored.first { $0.id == b.id }?.columnID, doing.id)
        XCTAssertEqual(stored.filter { $0.columnID == todo.id }.map(\.position).sorted(), [0, 1])
    }

    func testMoveCardClampsIndex() async throws {
        let session = await makeSession()
        let todo = session.columns[0]
        let doing = session.columns[1]
        await session.addCard(title: "A", to: todo.id)
        await session.addCard(title: "X", to: doing.id)
        let a = try XCTUnwrap(session.cards(in: todo.id).first)
        await session.moveCard(id: a.id, to: doing.id, at: 99)
        XCTAssertEqual(titles(session, doing), ["X", "A"])
        await session.moveCard(id: a.id, to: doing.id, at: -5)
        XCTAssertEqual(titles(session, doing), ["A", "X"])
    }

    func testColumnCRUDAndSettings() async throws {
        let store = InMemoryBoardStore()
        let session = await makeSession(store)
        await session.addColumn(title: "  Review ")
        await session.addColumn(title: "  ")
        XCTAssertEqual(session.columns.map(\.title), ["To Do", "Doing", "Done", "Review"])
        let review = try XCTUnwrap(session.columns.last)
        XCTAssertEqual(review.position, 3)

        await session.renameColumn(id: review.id, title: "QA")
        await session.setColumnColor(id: review.id, hex: "#FF8800")
        await session.setColumnIsDone(id: review.id, true)
        await session.setWIPLimit(id: review.id, 2)
        let updated = try XCTUnwrap(session.columns.last)
        XCTAssertEqual(updated.title, "QA")
        XCTAssertEqual(updated.colorHex, "#FF8800")
        XCTAssertTrue(updated.isDone)
        XCTAssertEqual(updated.wipLimit, 2)
        let stored = try await store.columns()
        XCTAssertEqual(stored.last, updated)

        await session.setColumnColor(id: review.id, hex: nil)
        await session.setWIPLimit(id: review.id, nil)
        XCTAssertNil(session.columns.last?.colorHex)
        XCTAssertNil(session.columns.last?.wipLimit)
    }

    func testMoveColumnReordersAndPersists() async throws {
        let store = InMemoryBoardStore()
        let session = await makeSession(store)
        let done = session.columns[2]
        await session.moveColumn(id: done.id, to: 0)
        XCTAssertEqual(session.columns.map(\.title), ["Done", "To Do", "Doing"])
        XCTAssertEqual(session.columns.map(\.position), [0, 1, 2])
        let stored = try await store.columns()
        XCTAssertEqual(stored.map(\.title), ["Done", "To Do", "Doing"])
    }

    func testIsOverLimit() async throws {
        let session = await makeSession()
        let todo = session.columns[0]
        await session.setWIPLimit(id: todo.id, 1)
        await session.addCard(title: "A", to: todo.id)
        XCTAssertFalse(session.isOverLimit(todo.id))
        await session.addCard(title: "B", to: todo.id)
        XCTAssertTrue(session.isOverLimit(todo.id))
        XCTAssertFalse(session.isOverLimit(session.columns[1].id))
    }

    func testDeleteColumnMovingCardsToTarget() async throws {
        let store = InMemoryBoardStore()
        let session = await makeSession(store)
        let todo = session.columns[0]
        let doing = session.columns[1]
        await session.addCard(title: "A", to: todo.id)
        await session.addCard(title: "X", to: doing.id)
        await session.deleteColumn(id: todo.id, moveCardsTo: doing.id)
        XCTAssertEqual(session.columns.map(\.title), ["Doing", "Done"])
        XCTAssertEqual(session.columns.map(\.position), [0, 1])
        XCTAssertEqual(titles(session, doing), ["X", "A"])
        XCTAssertEqual(session.cards(in: doing.id).map(\.position), [0, 1])
        let stored = try await store.cards()
        XCTAssertEqual(stored.count, 2)
        let storedColumns = try await store.columns()
        XCTAssertEqual(storedColumns.map(\.position), [0, 1])
    }

    func testDeleteColumnWithoutTargetDeletesCards() async throws {
        let store = InMemoryBoardStore()
        let session = await makeSession(store)
        let todo = session.columns[0]
        await session.addCard(title: "A", to: todo.id)
        await session.deleteColumn(id: todo.id, moveCardsTo: nil)
        XCTAssertEqual(session.columns.count, 2)
        XCTAssertTrue(session.cards.isEmpty)
        let stored = try await store.cards()
        XCTAssertTrue(stored.isEmpty)
    }

    func testRefusesToDeleteLastColumn() async throws {
        let store = InMemoryBoardStore()
        let session = await makeSession(store)
        let ids = session.columns.map(\.id)
        await session.deleteColumn(id: ids[0], moveCardsTo: nil)
        await session.deleteColumn(id: ids[1], moveCardsTo: nil)
        XCTAssertEqual(session.columns.map(\.id), [ids[2]])
        await session.deleteColumn(id: ids[2], moveCardsTo: nil)
        XCTAssertEqual(session.columns.map(\.id), [ids[2]])
        let stored = try await store.columns()
        XCTAssertEqual(stored.count, 1)
    }

    func testStoreFailureSetsErrorMessageAndKeepsStateConsistent() async throws {
        let store = FlakyStore()
        let session = await makeSession(store)
        XCTAssertNil(session.errorMessage)
        store.failing = true
        await session.addCard(title: "Lost", to: session.columns[0].id)
        XCTAssertEqual(session.errorMessage, "store down")
        XCTAssertTrue(session.cards.isEmpty)
        store.failing = false
        await session.addCard(title: "Kept", to: session.columns[0].id)
        XCTAssertNil(session.errorMessage)
        XCTAssertEqual(session.cards.map(\.title), ["Kept"])
    }

}

extension BoardSessionTests {
    // MARK: - Boards

    func testAddBoardSeedsColumnsAndSelectsIt() async throws {
        let store = InMemoryBoardStore()
        let session = await makeSession(store)
        await session.addBoard(title: "  Work ")
        await session.addBoard(title: "   ")
        XCTAssertEqual(session.boards.map(\.title), ["Personal", "Work"])
        XCTAssertEqual(session.boards.map(\.position), [0, 1])
        XCTAssertEqual(session.selectedBoard?.title, "Work")
        XCTAssertEqual(session.columns.map(\.title), ["To Do", "Doing", "Done"])
        XCTAssertEqual(session.columns.map(\.isDone), [false, false, true])
        let stored = try await store.columns()
        XCTAssertEqual(stored.count, 6)
        let storedBoards = try await store.boards()
        XCTAssertEqual(storedBoards.count, 2)
    }

    func testRenameAndColorBoard() async throws {
        let store = InMemoryBoardStore()
        let session = await makeSession(store)
        let id = session.boards[0].id
        await session.renameBoard(id: id, title: " Home ")
        await session.renameBoard(id: id, title: "  ")
        await session.setBoardColor(id: id, hex: "#112233")
        let stored = try await store.boards()
        XCTAssertEqual(stored.first?.title, "Home")
        XCTAssertEqual(stored.first?.colorHex, "#112233")
        await session.setBoardColor(id: id, hex: nil)
        XCTAssertNil(session.boards[0].colorHex)
    }

    func testMoveBoardReordersAndPersists() async throws {
        let store = InMemoryBoardStore()
        let session = await makeSession(store)
        await session.addBoard(title: "B")
        await session.addBoard(title: "C")
        await session.moveBoard(id: session.boards[2].id, to: 0)
        XCTAssertEqual(session.boards.map(\.title), ["C", "Personal", "B"])
        XCTAssertEqual(session.boards.map(\.position), [0, 1, 2])
        let stored = try await store.boards()
        XCTAssertEqual(stored.map(\.title), ["C", "Personal", "B"])
    }

    func testDeleteBoardCascadesAndSelectsNeighbor() async throws {
        let store = InMemoryBoardStore()
        let session = await makeSession(store)
        await session.addBoard(title: "B")
        await session.addBoard(title: "C")
        try await addCard(session, "In C")
        let b = session.boards[1]
        session.selectBoard(id: b.id)
        try await addCard(session, "In B")
        await session.deleteBoard(id: b.id)
        XCTAssertEqual(session.boards.map(\.title), ["Personal", "C"])
        XCTAssertEqual(session.boards.map(\.position), [0, 1])
        XCTAssertEqual(session.selectedBoard?.title, "C")
        XCTAssertEqual(session.cards.map(\.title), ["In C"])
        let storedCards = try await store.cards()
        XCTAssertEqual(storedCards.map(\.title), ["In C"])
        let storedColumns = try await store.columns()
        XCTAssertEqual(storedColumns.count, 6)
    }

    func testDeleteSelectedLastBoardInListSelectsPreviousAndRefusesLast() async throws {
        let session = await makeSession()
        await session.addBoard(title: "B")
        await session.deleteBoard(id: session.boards[1].id)
        XCTAssertEqual(session.selectedBoard?.title, "Personal")
        await session.deleteBoard(id: session.boards[0].id)
        XCTAssertEqual(session.boards.map(\.title), ["Personal"])
        XCTAssertEqual(session.columns.count, 3)
    }

    func testSelectingBoardsIsolatesColumnsAndCards() async throws {
        let session = await makeSession()
        let personal = session.boards[0]
        try await addCard(session, "P1")
        await session.addBoard(title: "Work")
        let work = session.boards[1]
        XCTAssertTrue(session.cards.isEmpty)
        await session.addColumn(title: "Review")
        try await addCard(session, "W1")
        XCTAssertEqual(session.columns.count, 4)
        XCTAssertEqual(session.cards.map(\.title), ["W1"])
        session.selectBoard(id: personal.id)
        XCTAssertEqual(session.columns.count, 3)
        XCTAssertEqual(session.cards.map(\.title), ["P1"])
        session.selectBoard(id: UUID())
        XCTAssertEqual(session.selectedBoardID, personal.id)
        XCTAssertEqual(session.cardCount(in: work.id), 1)
        XCTAssertEqual(session.total, 1)
    }

    func testBoardsSurviveReload() async throws {
        let store = InMemoryBoardStore()
        let first = await makeSession(store)
        await first.addBoard(title: "Work")
        try await addCard(first, "W1")
        let second = await makeSession(store)
        XCTAssertEqual(second.boards.map(\.title), ["Personal", "Work"])
        XCTAssertEqual(second.allCards.map(\.title), ["W1"])
        XCTAssertEqual(second.selectedBoard?.title, "Personal")
    }

    func testProgress() async throws {
        let session = await makeSession()
        let id = session.boards[0].id
        XCTAssertEqual(session.progress(for: id), 0)
        try await addCard(session, "A", column: 0)
        try await addCard(session, "B", column: 1)
        try await addCard(session, "C", column: 2)
        try await addCard(session, "D", column: 2)
        XCTAssertEqual(session.progress(for: id), 0.5, accuracy: 0.0001)
        XCTAssertEqual(session.cardCount(in: id), 4)
        await session.addBoard(title: "Empty")
        XCTAssertEqual(session.progress(for: session.boards[1].id), 0)
    }

    // MARK: - Filtering

    func testQueryMatchesTitleNotesAndLabelsIgnoringCaseAndDiacritics() async throws {
        let session = await makeFilterSession()
        try await addCard(session, "Reunión de equipo")
        try await addCard(session, "Pay rent", notes: "Transferencia BANCARIA")
        try await addCard(session, "Buy milk", labels: ["Café", "home"])
        try await addCard(session, "Other")
        XCTAssertFalse(session.isFiltering)
        let todo = session.columns[0].id
        XCTAssertEqual(session.visibleCount(in: todo), 4)

        session.query = "reunion"
        XCTAssertTrue(session.isFiltering)
        XCTAssertEqual(session.visibleCards(in: todo).map(\.title), ["Reunión de equipo"])
        session.query = "  BANCARIA "
        XCTAssertEqual(session.visibleCards(in: todo).map(\.title), ["Pay rent"])
        session.query = "cafe"
        XCTAssertEqual(session.visibleCards(in: todo).map(\.title), ["Buy milk"])
        session.query = "zzz"
        XCTAssertEqual(session.visibleCount(in: todo), 0)
        XCTAssertEqual(session.totalCount(in: todo), 4)
        session.query = "   "
        XCTAssertFalse(session.isFiltering)
        XCTAssertEqual(session.visibleCount(in: todo), 4)
    }

    func testLenses() async throws {
        let session = await makeFilterSession()
        try await addCard(session, "yesterday", due: date(day: 8))
        try await addCard(session, "today early", due: date(day: 9, hour: 0))
        try await addCard(session, "today late", due: date(day: 9, hour: 23))
        try await addCard(session, "friday", due: date(day: 11))
        try await addCard(session, "sunday", due: date(day: 13, hour: 23))
        try await addCard(session, "next monday", due: date(day: 14, hour: 0))
        try await addCard(session, "last sunday", due: date(day: 6, hour: 23))
        try await addCard(session, "no date")
        try await addCard(session, "done late", column: 2, due: date(day: 1))
        try await addCard(session, "done today", column: 2, due: date(day: 9))
        let todo = session.columns[0].id
        let done = session.columns[2].id

        session.lens = .today
        XCTAssertTrue(session.isFiltering)
        XCTAssertEqual(Set(session.visibleCards(in: todo).map(\.title)), ["today early", "today late"])
        XCTAssertEqual(session.visibleCount(in: done), 0)
        session.lens = .thisWeek
        XCTAssertEqual(
            Set(session.visibleCards(in: todo).map(\.title)),
            ["yesterday", "today early", "today late", "friday", "sunday"]
        )
        session.lens = .overdue
        XCTAssertEqual(Set(session.visibleCards(in: todo).map(\.title)), ["yesterday", "last sunday"])
        XCTAssertEqual(session.visibleCount(in: done), 0)
        session.lens = .all
        XCTAssertFalse(session.isFiltering)
        XCTAssertEqual(session.visibleCount(in: done), 2)
    }

    func testLensCombinesWithQueryAndCounts() async throws {
        let session = await makeFilterSession()
        try await addCard(session, "pay rent", due: date(day: 8))
        try await addCard(session, "pay phone", due: date(day: 9))
        try await addCard(session, "call mom", due: date(day: 9))
        await session.addBoard(title: "Work")
        try await addCard(session, "pay vendor", due: date(day: 1))
        try await addCard(session, "ship", due: date(day: 11))
        let personal = session.boards[0].id
        let work = session.boards[1].id

        XCTAssertEqual(session.lensCount(.all), 5)
        XCTAssertEqual(session.lensCount(.today), 2)
        XCTAssertEqual(session.lensCount(.thisWeek), 4)
        XCTAssertEqual(session.lensCount(.overdue), 2)

        session.query = "pay"
        XCTAssertEqual(session.lensCount(.all), 3)
        XCTAssertEqual(session.lensCount(.today), 1)
        XCTAssertEqual(session.lensCount(.overdue), 2)
        XCTAssertEqual(session.matchCount(forBoard: personal), 2)
        XCTAssertEqual(session.matchCount(forBoard: work), 1)

        session.lens = .today
        XCTAssertEqual(session.matchCount(forBoard: personal), 1)
        XCTAssertEqual(session.matchCount(forBoard: work), 0)
    }

    func testVisibleBoardsAndTotals() async throws {
        let session = await makeFilterSession()
        try await addCard(session, "alpha")
        try await addCard(session, "beta")
        await session.addBoard(title: "Work")
        try await addCard(session, "gamma")
        await session.addBoard(title: "Empty")
        let personal = session.boards[0]
        let work = session.boards[1]
        session.selectBoard(id: personal.id)

        XCTAssertEqual(session.visibleBoards.count, 3)
        XCTAssertEqual(session.matchCount(forBoard: work.id), 1)
        XCTAssertEqual(session.visibleTotal, 2)
        XCTAssertEqual(session.total, 2)

        session.query = "alp"
        XCTAssertEqual(session.visibleBoards.map(\.title), ["Personal"])
        XCTAssertEqual(session.visibleTotal, 1)
        XCTAssertEqual(session.total, 2)

        session.query = "gamma"
        XCTAssertEqual(session.visibleBoards.map(\.title), ["Personal", "Work"])
        XCTAssertEqual(session.visibleTotal, 0)

        session.selectBoard(id: work.id)
        XCTAssertEqual(session.query, "gamma")
        XCTAssertEqual(session.visibleTotal, 1)
        XCTAssertEqual(session.total, 1)
    }

    func testMoveCardKeepsUnfilteredIndexesWhileFiltering() async throws {
        let session = await makeFilterSession()
        for name in ["A", "B", "C"] { try await addCard(session, name) }
        let todo = session.columns[0]
        session.query = "a"
        let a = try XCTUnwrap(session.cards(in: todo.id).first)
        await session.moveCard(id: a.id, to: todo.id, at: 2)
        XCTAssertEqual(titles(session, todo), ["B", "C", "A"])
    }

    // MARK: - Sub-boards

    private func titles(_ boards: [Board]) -> [String] { boards.map(\.title) }

    /// Personal, IDBi (id-backend, id-pass).
    private func makeTree(_ store: any BoardStore = InMemoryBoardStore()) async -> (BoardSession, Board, Board, Board) {
        let session = await makeSession(store)
        await session.addBoard(title: "IDBi")
        let root = session.boards.first { $0.title == "IDBi" }!
        await session.addBoard(title: "id-backend", parent: root.id)
        await session.addBoard(title: "id-pass", parent: root.id)
        let backend = session.boards.first { $0.title == "id-backend" }!
        let pass = session.boards.first { $0.title == "id-pass" }!
        return (session, root, backend, pass)
    }

    func testAddSubBoardsOrdersSiblingsAndSeedsColumns() async throws {
        let store = InMemoryBoardStore()
        let (session, root, backend, pass) = await makeTree(store)
        XCTAssertEqual(titles(session.rootBoards), ["Personal", "IDBi"])
        XCTAssertEqual(titles(session.children(of: root.id)), ["id-backend", "id-pass"])
        XCTAssertEqual([backend.position, pass.position], [0, 1])
        XCTAssertEqual(backend.parentID, root.id)
        XCTAssertEqual(titles(session.boards), ["Personal", "IDBi", "id-backend", "id-pass"], "boards stay in tree order")
        XCTAssertEqual(session.selectedBoardID, pass.id)
        XCTAssertEqual(session.columns.map(\.title), ["To Do", "Doing", "Done"], "a sub-board has its own columns")
        XCTAssertEqual(session.depth(of: root.id), 1)
        XCTAssertEqual(session.depth(of: backend.id), 2)
        XCTAssertEqual(session.path(of: backend.id), "IDBi › id-backend")
        let stored = try await store.boards()
        XCTAssertEqual(stored.first { $0.id == pass.id }?.parentID, root.id)
    }

    func testAddSubBoardRefusesUnknownParentAndTooDeep() async throws {
        let (session, _, backend, _) = await makeTree()
        await session.addBoard(title: "ghost", parent: UUID())
        XCTAssertFalse(session.boards.contains { $0.title == "ghost" })
        await session.addBoard(title: "api", parent: backend.id)
        let api = try XCTUnwrap(session.boards.first { $0.title == "api" })
        XCTAssertEqual(session.depth(of: api.id), 3)
        XCTAssertFalse(session.canAddBoard(under: api.id))
        await session.addBoard(title: "too deep", parent: api.id)
        XCTAssertFalse(session.boards.contains { $0.title == "too deep" })
    }

    func testMoveBoardStaysWithinSiblings() async throws {
        let (session, root, backend, pass) = await makeTree()
        await session.moveBoard(id: pass.id, to: 0)
        XCTAssertEqual(titles(session.children(of: root.id)), ["id-pass", "id-backend"])
        XCTAssertEqual(titles(session.boards), ["Personal", "IDBi", "id-pass", "id-backend"])
        XCTAssertEqual(session.boards.first { $0.id == backend.id }?.position, 1)
        XCTAssertEqual(titles(session.rootBoards), ["Personal", "IDBi"], "top-level order untouched")
    }

    func testSetParentNestsReindexesAndPersists() async throws {
        let store = InMemoryBoardStore()
        let (session, root, backend, pass) = await makeTree(store)
        await session.setParent(id: backend.id, to: nil)
        XCTAssertEqual(titles(session.rootBoards), ["Personal", "IDBi", "id-backend"])
        XCTAssertEqual(titles(session.children(of: root.id)), ["id-pass"])
        XCTAssertEqual(session.boards.first { $0.id == pass.id }?.position, 0, "old siblings are renumbered")
        await session.setParent(id: backend.id, to: root.id, at: 0)
        XCTAssertEqual(titles(session.children(of: root.id)), ["id-backend", "id-pass"])
        XCTAssertEqual(titles(session.boards), ["Personal", "IDBi", "id-backend", "id-pass"])
        let stored = try await store.boards()
        XCTAssertEqual(stored.first { $0.id == backend.id }?.parentID, root.id)
        XCTAssertEqual(stored.first { $0.id == pass.id }?.position, 1)
    }

    func testSetParentRefusesCyclesAndDepth() async throws {
        let (session, root, backend, pass) = await makeTree()
        await session.addBoard(title: "api", parent: backend.id)
        let api = try XCTUnwrap(session.boards.first { $0.title == "api" })
        for (id, parent) in [(root.id, root.id), (root.id, backend.id), (root.id, api.id), (backend.id, api.id)] {
            XCTAssertFalse(session.canSetParent(id: id, to: parent))
            await session.setParent(id: id, to: parent)
        }
        XCTAssertNil(session.boards.first { $0.id == root.id }?.parentID)
        XCTAssertEqual(session.boards.first { $0.id == backend.id }?.parentID, root.id)
        // IDBi (3 levels with its subtree) cannot go under another board.
        XCTAssertFalse(session.canSetParent(id: root.id, to: session.rootBoards[0].id))
        // id-pass is a leaf: it can go under api? no (level 4), but under Personal yes.
        XCTAssertFalse(session.canSetParent(id: pass.id, to: api.id))
        XCTAssertTrue(session.canSetParent(id: pass.id, to: session.rootBoards[0].id))
        XCTAssertFalse(session.canSetParent(id: pass.id, to: UUID()))
    }

    func testDeleteParentCascadesToChildrenAndReportsImpact() async throws {
        let store = InMemoryBoardStore()
        let (session, root, backend, pass) = await makeTree(store)
        session.selectBoard(id: backend.id)
        try await addCard(session, "in backend")
        session.selectBoard(id: pass.id)
        try await addCard(session, "in pass")
        let impact = session.deletionImpact(of: root.id)
        XCTAssertEqual(impact.boards, 3)
        XCTAssertEqual(impact.columns, 9)
        XCTAssertEqual(impact.cards, 2)

        await session.deleteBoard(id: root.id)
        XCTAssertEqual(titles(session.boards), ["Personal"])
        XCTAssertEqual(session.selectedBoard?.title, "Personal")
        let boards = try await store.boards()
        let columns = try await store.columns()
        let cards = try await store.cards()
        XCTAssertEqual(boards.count, 1)
        XCTAssertEqual(columns.count, 3)
        XCTAssertTrue(cards.isEmpty)
    }

    func testDeletingAChildSelectsItsParentAndRenumbersSiblings() async throws {
        let (session, root, backend, pass) = await makeTree()
        session.selectBoard(id: backend.id)
        await session.deleteBoard(id: backend.id)
        XCTAssertEqual(session.selectedBoardID, root.id)
        XCTAssertEqual(session.boards.first { $0.id == pass.id }?.position, 0)
    }

    func testDeleteRefusesWhenItWouldRemoveEveryBoard() async throws {
        let session = await makeSession()
        let root = try XCTUnwrap(session.boards.first)
        await session.addBoard(title: "child", parent: root.id)
        await session.deleteBoard(id: root.id)
        XCTAssertEqual(session.boards.count, 2)
    }

    func testTreeSurvivesReloadAndOrphansBecomeTopLevel() async throws {
        let store = InMemoryBoardStore()
        let (_, root, _, _) = await makeTree(store)
        var orphan = Board(id: UUID(), title: "orphan", colorHex: nil, position: 9, parentID: UUID(), createdAt: Date(), updatedAt: Date())
        try await store.save(orphan)
        orphan.parentID = nil
        let reloaded = await makeSession(store)
        XCTAssertEqual(titles(reloaded.children(of: root.id)), ["id-backend", "id-pass"])
        XCTAssertTrue(reloaded.rootBoards.contains { $0.title == "orphan" })
        XCTAssertEqual(reloaded.depth(of: try XCTUnwrap(reloaded.boards.first { $0.title == "orphan" }).id), 1)
    }

    func testFilteringKeepsAncestorsOfMatchingSubBoards() async throws {
        let (session, root, backend, _) = await makeTree()
        session.selectBoard(id: backend.id)
        try await addCard(session, "needle")
        session.selectBoard(id: session.rootBoards[0].id)
        session.query = "needle"
        XCTAssertEqual(titles(session.visibleBoards), ["Personal", "IDBi", "id-backend"])
        XCTAssertTrue(session.visibleBoards.contains { $0.id == root.id })
    }
}
