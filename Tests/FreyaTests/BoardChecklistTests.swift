import XCTest

@MainActor
final class BoardChecklistTests: XCTestCase {
    private struct Failure: Error {}

    private final class FlakyChecklist: ChecklistStore, @unchecked Sendable {
        let inner = InMemoryChecklistStore()
        var failing = false
        func checklistItems() async throws -> [ChecklistItem] { try await inner.checklistItems() }
        func save(_ item: ChecklistItem) async throws { if failing { throw Failure() }; try await inner.save(item) }
        func deleteChecklistItem(id: UUID) async throws { if failing { throw Failure() }; try await inner.deleteChecklistItem(id: id) }
        func deleteChecklistItems(cardID: UUID) async throws { if failing { throw Failure() }; try await inner.deleteChecklistItems(cardID: cardID) }
    }

    private func make(_ checklist: any ChecklistStore = InMemoryChecklistStore()) async -> (BoardSession, UUID) {
        let session = BoardSession(store: InMemoryBoardStore(), checklist: checklist)
        await session.load()
        let column = session.columns[0]
        await session.addCard(title: "Card", to: column.id)
        return (session, session.allCards[0].id)
    }

    func testAddTrimsIgnoresBlankAndOrders() async {
        let (session, card) = await make()
        await session.addChecklistItem(text: "  one ", to: card)
        await session.addChecklistItem(text: "   ", to: card)
        await session.addChecklistItem(text: "two", to: card)
        await session.addChecklistItem(text: "ghost", to: UUID())
        XCTAssertEqual(session.checklist(for: card).map(\.text), ["one", "two"])
        XCTAssertEqual(session.checklist(for: card).map(\.position), [0, 1])
    }

    func testProgress() async {
        let (session, card) = await make()
        XCTAssertNil(session.progress(of: card))
        await session.addChecklistItem(text: "a", to: card)
        await session.addChecklistItem(text: "b", to: card)
        XCTAssertEqual(session.progress(of: card), 0)
        await session.toggleChecklistItem(id: session.checklist(for: card)[0].id)
        XCTAssertEqual(session.progress(of: card), 0.5)
        await session.toggleChecklistItem(id: session.checklist(for: card)[1].id)
        XCTAssertEqual(session.progress(of: card), 1)
        await session.toggleChecklistItem(id: session.checklist(for: card)[1].id)
        XCTAssertEqual(session.progress(of: card), 0.5)
    }

    func testRenameDeleteAndReindex() async {
        let (session, card) = await make()
        for text in ["a", "b", "c"] { await session.addChecklistItem(text: text, to: card) }
        let ids = session.checklist(for: card).map(\.id)
        await session.renameChecklistItem(id: ids[1], text: " B2 ")
        await session.renameChecklistItem(id: ids[0], text: "  ")
        XCTAssertEqual(session.checklist(for: card).map(\.text), ["a", "B2", "c"])
        await session.deleteChecklistItem(id: ids[0])
        XCTAssertEqual(session.checklist(for: card).map(\.text), ["B2", "c"])
        XCTAssertEqual(session.checklist(for: card).map(\.position), [0, 1])
    }

    func testMove() async {
        let (session, card) = await make()
        for text in ["a", "b", "c"] { await session.addChecklistItem(text: text, to: card) }
        let ids = session.checklist(for: card).map(\.id)
        await session.moveChecklistItem(id: ids[2], to: 0)
        XCTAssertEqual(session.checklist(for: card).map(\.text), ["c", "a", "b"])
        await session.moveChecklistItem(id: ids[2], to: 99)
        XCTAssertEqual(session.checklist(for: card).map(\.text), ["a", "b", "c"])
        XCTAssertEqual(session.checklist(for: card).map(\.position), [0, 1, 2])
    }

    func testPersistsAndReloads() async throws {
        let checklist = InMemoryChecklistStore()
        let store = InMemoryBoardStore()
        let session = BoardSession(store: store, checklist: checklist)
        await session.load()
        await session.addCard(title: "Card", to: session.columns[0].id)
        let card = session.allCards[0].id
        await session.addChecklistItem(text: "a", to: card)
        await session.toggleChecklistItem(id: session.checklist(for: card)[0].id)
        let stored = try await checklist.checklistItems()
        XCTAssertEqual(stored.map(\.text), ["a"])
        XCTAssertTrue(stored[0].isDone)

        let reopened = BoardSession(store: store, checklist: checklist)
        await reopened.load()
        XCTAssertEqual(reopened.progress(of: card), 1)
    }

    func testFailedWriteRollsBack() async {
        let checklist = FlakyChecklist()
        let (session, card) = await make(checklist)
        await session.addChecklistItem(text: "a", to: card)
        checklist.failing = true
        await session.addChecklistItem(text: "b", to: card)
        XCTAssertNotNil(session.errorMessage)
        XCTAssertEqual(session.checklist(for: card).map(\.text), ["a"])
        await session.toggleChecklistItem(id: session.checklist(for: card)[0].id)
        XCTAssertEqual(session.progress(of: card), 0)
    }

    func testDeleteCardRemovesItsItemsInStateAndStore() async throws {
        let checklist = InMemoryChecklistStore()
        let (session, card) = await make(checklist)
        await session.addCard(title: "Other", to: session.columns[0].id)
        let other = session.allCards[1].id
        await session.addChecklistItem(text: "a", to: card)
        await session.addChecklistItem(text: "b", to: other)
        await session.deleteCard(id: card)
        XCTAssertEqual(session.allChecklistItems.map(\.cardID), [other])
        let stored = try await checklist.checklistItems()
        XCTAssertEqual(stored.map(\.cardID), [other])
    }

    func testDeleteColumnRemovesItemsOnlyWhenCardsAreDeleted() async throws {
        let checklist = InMemoryChecklistStore()
        let (session, card) = await make(checklist)
        let source = session.columns[0].id
        await session.addChecklistItem(text: "a", to: card)
        await session.deleteColumn(id: source, moveCardsTo: session.columns[1].id)
        XCTAssertEqual(session.checklist(for: card).count, 1, "moved cards keep their checklist")

        let target = session.allCards[0].columnID
        await session.deleteColumn(id: target, moveCardsTo: nil)
        XCTAssertTrue(session.allChecklistItems.isEmpty)
        let stored = try await checklist.checklistItems()
        XCTAssertTrue(stored.isEmpty)
    }

    func testDeleteBoardRemovesItsItems() async throws {
        let checklist = InMemoryChecklistStore()
        let (session, card) = await make(checklist)
        await session.addChecklistItem(text: "a", to: card)
        await session.addBoard(title: "Second")
        await session.addCard(title: "Y", to: session.columns[0].id)
        let keptCard = session.cards[0].id
        await session.addChecklistItem(text: "b", to: keptCard)
        let first = session.boards.first { $0.title == "Personal" }!
        await session.deleteBoard(id: first.id)
        XCTAssertEqual(session.allChecklistItems.map(\.cardID), [keptCard])
        let stored = try await checklist.checklistItems()
        XCTAssertEqual(stored.map(\.cardID), [keptCard])
    }

    func testFirstTickMovesCardFromFirstColumnToNext() async {
        let (session, card) = await make()
        await session.addChecklistItem(text: "a", to: card)
        await session.addChecklistItem(text: "b", to: card)
        await session.toggleChecklistItem(id: session.checklist(for: card)[0].id)
        let columns = session.columns
        XCTAssertEqual(session.allCards.first { $0.id == card }?.columnID, columns[1].id)
    }

    func testAllItemsDoneMovesCardToDoneColumn() async {
        let (session, card) = await make()
        await session.addChecklistItem(text: "a", to: card)
        await session.addChecklistItem(text: "b", to: card)
        for item in session.checklist(for: card) { await session.toggleChecklistItem(id: item.id) }
        let done = session.columns.first(where: \.isDone)
        XCTAssertNotNil(done)
        XCTAssertEqual(session.allCards.first { $0.id == card }?.columnID, done?.id)
    }
}
