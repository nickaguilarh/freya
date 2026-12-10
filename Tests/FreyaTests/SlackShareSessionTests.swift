import XCTest

@MainActor
final class SlackShareSessionTests: XCTestCase {
    private struct Boom: LocalizedError {
        var errorDescription: String? { "boom" }
    }

    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15 UTC

    private func board() -> Board {
        Board(id: UUID(), title: "Q&A <Plan>", colorHex: nil, position: 0, createdAt: now, updatedAt: now)
    }

    private func column(_ board: Board, _ title: String, _ position: Int, done: Bool = false) -> BoardColumn {
        BoardColumn(id: UUID(), boardID: board.id, title: title, colorHex: nil, position: position,
                    isDone: done, wipLimit: nil, createdAt: now, updatedAt: now)
    }

    private func card(_ column: BoardColumn, _ title: String, position: Int = 0, priority: Int = 0,
                      due: Date? = nil, labels: [String] = [], notes: String = "") -> BoardCard {
        BoardCard(id: UUID(), columnID: column.id, title: title, notes: notes, priority: priority,
                  dueDate: due, labels: labels, position: position, createdAt: now, updatedAt: now)
    }

    private func session(_ slack: InMemorySlack, channel: String? = "#general", enabled: Bool = true) -> SlackShareSession {
        SlackShareSession(slack: slack, channel: { channel }, isEnabled: { enabled })
    }

    // MARK: Formatter

    func testEscapesSlackSpecialCharacters() {
        XCTAssertEqual(SlackMessageFormatter.escape("a & b <c> &amp;"), "a &amp; b &lt;c&gt; &amp;amp;")
    }

    func testCardMessageHasAllParts() {
        let b = board()
        let col = column(b, "Doing", 0)
        let c = card(col, "Fix <bug>", priority: 3, due: now, labels: ["ops", "api"], notes: "  details & more  ")
        let text = SlackMessageFormatter.card(c, board: b, column: col, calendar: calendar)
        XCTAssertEqual(text, """
        *Fix &lt;bug&gt;*
        Q&amp;A &lt;Plan&gt; › Doing
        Priority: High
        Due: 2027-01-15
        Labels: `ops` `api`
        details &amp; more
        """)
    }

    func testCardOmitsEmptyParts() {
        let b = board()
        let col = column(b, "Todo", 0)
        let text = SlackMessageFormatter.card(card(col, "Plain"), board: b, column: col, calendar: calendar)
        XCTAssertEqual(text, "*Plain*\nQ&amp;A &lt;Plan&gt; › Todo")
    }

    func testNotesAreTrimmedTo280Characters() {
        let b = board()
        let col = column(b, "Todo", 0)
        let text = SlackMessageFormatter.card(card(col, "T", notes: String(repeating: "x", count: 500)),
                                              board: b, column: col, calendar: calendar)
        XCTAssertTrue(text.hasSuffix(String(repeating: "x", count: 280) + "…"))
        XCTAssertFalse(text.contains(String(repeating: "x", count: 281)))
    }

    func testSummaryCountsColumnsAndListsOpenCards() {
        let b = board()
        let todo = column(b, "Todo", 0)
        let done = column(b, "Done", 1, done: true)
        let cards = [card(todo, "B", position: 1, priority: 2), card(todo, "A", position: 0, due: now), card(done, "Old")]
        let text = SlackMessageFormatter.boardSummary(board: b, columns: [done, todo], cards: cards, calendar: calendar)
        XCTAssertEqual(text, """
        *Q&amp;A &lt;Plan&gt;*
        • Todo: 2
        • Done: 1

        *Open cards*
        • A (due 2027-01-15)
        • B (Medium)
        """)
    }

    func testSummaryCapsAt25Cards() {
        let b = board()
        let col = column(b, "Todo", 0)
        let cards = (0..<30).map { card(col, "C\($0)", position: $0) }
        let text = SlackMessageFormatter.boardSummary(board: b, columns: [col], cards: cards, calendar: calendar)
        XCTAssertTrue(text.contains("• C24"))
        XCTAssertFalse(text.contains("• C25"))
        XCTAssertTrue(text.hasSuffix("…and 5 more"))
    }

    // MARK: Session

    func testSharingACardPostsAndReportsSent() async {
        let slack = InMemorySlack()
        let b = board()
        let col = column(b, "Todo", 0)
        let s = session(slack)
        await s.shareCard(card(col, "Ship"), board: b, column: col)
        XCTAssertEqual(slack.sent.count, 1)
        XCTAssertEqual(slack.sent.first?.channel, "#general")
        XCTAssertTrue(slack.sent.first?.text.contains("*Ship*") == true)
        XCTAssertEqual(s.status, .sent("Sent to #general"))
        s.clearStatus()
        XCTAssertEqual(s.status, .idle)
    }

    func testSharingASummaryPosts() async {
        let slack = InMemorySlack()
        let b = board()
        let col = column(b, "Todo", 0)
        let s = session(slack)
        await s.shareBoardSummary(board: b, columns: [col], cards: [card(col, "A")])
        XCTAssertEqual(slack.sent.count, 1)
        XCTAssertEqual(s.status, .sent("Sent to #general"))
    }

    func testDisabledFailsWithoutSending() async {
        let slack = InMemorySlack()
        let s = session(slack, enabled: false)
        await s.shareBoardSummary(board: board(), columns: [], cards: [])
        XCTAssertEqual(s.status, .failed("Connect the Slack MCP server in Integrations first."))
        XCTAssertTrue(slack.sent.isEmpty)
    }

    func testMissingChannelFails() async {
        for channel in [nil, "  "] as [String?] {
            let slack = InMemorySlack()
            let s = session(slack, channel: channel)
            await s.shareBoardSummary(board: board(), columns: [], cards: [])
            guard case .failed = s.status else { return XCTFail("expected failure") }
            XCTAssertTrue(slack.sent.isEmpty)
        }
    }

    func testPortErrorBecomesReadableFailure() async {
        let slack = InMemorySlack()
        slack.failure = Boom()
        let s = session(slack)
        await s.shareBoardSummary(board: board(), columns: [], cards: [])
        XCTAssertEqual(s.status, .failed("boom"))
        XCTAssertTrue(slack.sent.isEmpty)
    }
}
