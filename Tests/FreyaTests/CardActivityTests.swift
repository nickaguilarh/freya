import XCTest

@MainActor
final class CardActivityTests: XCTestCase {
    private func makeSession() async -> (BoardSession, InMemoryCardActivityStore) {
        let activity = InMemoryCardActivityStore()
        let session = BoardSession(store: InMemoryBoardStore(), activity: activity)
        await session.load()
        return (session, activity)
    }

    private func kinds(_ activity: InMemoryCardActivityStore) async throws -> [CardActivity.Kind] {
        try await activity.activity(since: .distantPast).map(\.kind)
    }

    func testCreateAndEditRecordOneEventPerChangedField() async throws {
        let (session, activity) = await makeSession()
        let column = try XCTUnwrap(session.columns.first)
        await session.addCard(title: "Ship", to: column.id)
        var card = try XCTUnwrap(session.cards.first)
        card.priority = 3
        card.notes = "details"
        await session.updateCard(card)
        let recorded = try await kinds(activity)
        XCTAssertEqual(Set(recorded), [.created, .priority, .notes])
        XCTAssertEqual(recorded.count, 3)
        let priority = try await activity.activity(since: .distantPast).first { $0.kind == .priority }
        XCTAssertEqual(priority?.from, "none")
        XCTAssertEqual(priority?.to, "high")
    }

    func testUnchangedSaveRecordsNothing() async throws {
        let (session, activity) = await makeSession()
        await session.addCard(title: "A", to: try XCTUnwrap(session.columns.first).id)
        await session.updateCard(try XCTUnwrap(session.cards.first))
        let recorded = try await kinds(activity)
        XCTAssertEqual(recorded, [.created])
    }

    func testMoveBetweenColumnsRecordsTitlesAndDoneFlag() async throws {
        let (session, activity) = await makeSession()
        let first = try XCTUnwrap(session.columns.first)
        let last = try XCTUnwrap(session.columns.last)
        await session.setColumnIsDone(id: last.id, true)
        await session.addCard(title: "A", to: first.id)
        let card = try XCTUnwrap(session.cards.first)
        await session.moveCard(id: card.id, to: last.id, at: 0)
        let moved = try await activity.activity(cardID: card.id, limit: 10).first { $0.kind == .moved }
        XCTAssertEqual(moved?.from, first.title)
        XCTAssertEqual(moved?.to, last.title)
        XCTAssertEqual(moved?.toIsDone, true)
    }

    func testReorderInsideColumnAndDeleteKeepsTrail() async throws {
        let (session, activity) = await makeSession()
        let column = try XCTUnwrap(session.columns.first)
        await session.addCard(title: "A", to: column.id)
        await session.addCard(title: "B", to: column.id)
        let card = try XCTUnwrap(session.cards.first)
        await session.moveCard(id: card.id, to: column.id, at: 1)
        let moves = try await kinds(activity).filter { $0 == .moved }
        XCTAssertTrue(moves.isEmpty)
        await session.deleteCard(id: card.id)
        let history = try await activity.activity(cardID: card.id, limit: 10)
        XCTAssertEqual(history.first?.kind, .deleted)
    }

    func testChecklistEventsAndHistory() async throws {
        let (session, _) = await makeSession()
        await session.addCard(title: "A", to: try XCTUnwrap(session.columns.first).id)
        let card = try XCTUnwrap(session.cards.first)
        await session.addChecklistItem(text: "step", to: card.id)
        let item = try XCTUnwrap(session.checklist(for: card.id).first)
        await session.toggleChecklistItem(id: item.id)
        await session.toggleChecklistItem(id: item.id)
        let history = await session.history(of: card.id)
        XCTAssertEqual(Set(history.map(\.kind)), [.created, .checklistAdded, .checklistDone, .checklistReopened])
    }
}
