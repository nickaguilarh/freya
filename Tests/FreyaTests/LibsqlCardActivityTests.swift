import XCTest

/// Card activity persistence (schema v11) against a temp local libSQL file. No network.
final class LibsqlCardActivityTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("freya-activity-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    private func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_700_000_000 + seconds) }

    func testRoundTripOrderingAndNullFields() async throws {
        let store = LibsqlWorkStore(path: directory.appendingPathComponent("freya.db"))
        let card = UUID()
        let board = UUID()
        try await store.record([
            CardActivity(cardID: card, boardID: board, kind: .created, to: "Todo", at: date(1)),
            CardActivity(cardID: card, boardID: nil, kind: .moved, from: "Todo", to: "Done", toIsDone: true, at: date(2)),
            CardActivity(cardID: UUID(), boardID: board, kind: .title, at: date(3))
        ])
        let forCard = try await store.activity(cardID: card, limit: 10)
        XCTAssertEqual(forCard.map(\.kind), [.moved, .created])
        XCTAssertEqual(forCard.first?.toIsDone, true)
        XCTAssertNil(forCard.first?.boardID)
        XCTAssertEqual(forCard.last?.boardID, board)
        let since = try await store.activity(since: date(2))
        XCTAssertEqual(since.count, 2)
        XCTAssertEqual(since.first?.kind, .moved)
    }

    func testEventsSurviveCardDeletion() async throws {
        let store = LibsqlWorkStore(path: directory.appendingPathComponent("freya.db"))
        let card = UUID()
        try await store.record([CardActivity(cardID: card, boardID: nil, kind: .deleted, at: date(1))])
        try await store.deleteCard(id: card)
        let events = try await store.activity(cardID: card, limit: 5)
        XCTAssertEqual(events.count, 1)
    }
}
