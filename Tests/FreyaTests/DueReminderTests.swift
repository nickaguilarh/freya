import XCTest

@MainActor
final class DueReminderTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func date(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, in cal: Calendar? = nil) -> Date {
        (cal ?? calendar).date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    private let todo = UUID()
    private let done = UUID()

    private func card(_ title: String, due: Date?, column: UUID? = nil) -> BoardCard {
        BoardCard(id: UUID(), columnID: column ?? todo, title: title, notes: "", priority: 0, dueDate: due, labels: [],
                  position: 0, createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0))
    }

    private func plan(_ cards: [BoardCard], now: Date, config: RemindersConfig = RemindersConfig(), reminded: Set<UUID> = []) -> [DueReminder] {
        DueReminderPlanner.upcoming(cards: cards, doneColumnIDs: [done], config: config, now: now, calendar: calendar, alreadyReminded: reminded)
    }

    // MARK: - Planner

    func testDueTodayFiresAtConfiguredTime() {
        let result = plan([card("A", due: date(12, 9, 17))], now: date(12, 9, 7))
        XCTAssertEqual(result.map(\.fireDate), [date(12, 9, 9)])
        XCTAssertEqual(result.first?.dueToday.map(\.title), ["A"])
    }

    func testDueTomorrowFiresTomorrowAndNeverInThePast() {
        let result = plan([card("A", due: date(12, 10, 17)), card("B", due: date(12, 9, 8))], now: date(12, 9, 10))
        XCTAssertEqual(result.map(\.fireDate), [date(12, 10, 9)])
        XCTAssertEqual(result.first?.cards.map(\.title), ["A"])
    }

    func testOverdueGetsOneReminderAtNextConfiguredTime() {
        let late = card("Late", due: date(12, 5, 10))
        XCTAssertEqual(plan([late], now: date(12, 9, 7)).first?.fireDate, date(12, 9, 9))
        XCTAssertEqual(plan([late], now: date(12, 9, 10)).first?.fireDate, date(12, 10, 9))
        XCTAssertEqual(plan([late], now: date(12, 9, 10)).first?.overdue.map(\.title), ["Late"])
        XCTAssertTrue(plan([late], now: date(12, 9, 10), reminded: [late.id]).isEmpty)
    }

    func testDoneColumnAndNoDueDateAreSkipped() {
        let cards = [card("Done", due: date(12, 10, 10), column: done), card("None", due: nil)]
        XCTAssertTrue(plan(cards, now: date(12, 9, 7)).isEmpty)
    }

    func testDisabledPlansNothing() {
        var config = RemindersConfig()
        config.enabled = false
        XCTAssertTrue(plan([card("A", due: date(12, 10, 10))], now: date(12, 9, 7), config: config).isEmpty)
    }

    func testDayBeforeAddsASecondReminder() {
        var config = RemindersConfig()
        config.remindDayBefore = true
        let result = plan([card("A", due: date(12, 11, 10))], now: date(12, 9, 7), config: config)
        XCTAssertEqual(result.map(\.fireDate), [date(12, 10, 9), date(12, 11, 9)])
        XCTAssertEqual(result.first?.dueTomorrow.map(\.title), ["A"])
        XCTAssertEqual(result.last?.dueToday.map(\.title), ["A"])
    }

    func testGroupingText() {
        let result = plan([card("A", due: date(12, 9, 17)), card("B", due: date(12, 9, 18)), card("C", due: date(12, 9, 19)),
                           card("Old", due: date(12, 1))], now: date(12, 9, 7))
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].body, "3 tasks due today: A, B, C\n1 task overdue: Old")
        XCTAssertEqual(result[0].identifier(calendar: calendar), "freya.due.2026-12-09")
    }

    func testDaylightSavingKeepsLocalTime() {
        var ny = Calendar(identifier: .gregorian)
        ny.timeZone = TimeZone(identifier: "America/New_York")!
        var config = RemindersConfig()
        config.hour = 9
        // 2026-03-08 is the spring-forward day in New York.
        let now = date(3, 7, 12, in: ny)
        let due = card("A", due: date(3, 9, 12, in: ny))
        let result = DueReminderPlanner.upcoming(cards: [due], doneColumnIDs: [], config: config, now: now, calendar: ny)
        XCTAssertEqual(result.map(\.fireDate), [date(3, 9, 9, in: ny)])
        var gap = config
        gap.hour = 2
        let inGap = DueReminderPlanner.upcoming(cards: [card("G", due: date(3, 8, 12, in: ny))], doneColumnIDs: [], config: gap,
                                                now: now, calendar: ny)
        XCTAssertEqual(inGap.count, 1)
        XCTAssertEqual(ny.component(.hour, from: inGap[0].fireDate), 3)
    }

    // MARK: - Session

    private final class ManualScheduler: SchedulerPort {
        var pending: [(delay: Duration, work: @MainActor () -> Void, id: Int)] = []
        var cancelled = 0
        private var next = 0

        func schedule(after delay: Duration, _ work: @escaping @MainActor () -> Void) -> () -> Void {
            next += 1
            let id = next
            // Like the real scheduler: a timer that has run is gone.
            pending.append((delay, { [weak self] in
                self?.pending.removeAll { $0.id == id }
                work()
            }, id))
            return { [weak self] in
                self?.cancelled += 1
                self?.pending.removeAll { $0.id == id }
            }
        }
    }

    private final class Clock { var now: Date; init(_ now: Date) { self.now = now } }

    private func makeSession(clock: Clock, config: @escaping () -> RemindersConfig = { RemindersConfig() }) async
        -> (DueReminderSession, BoardSession, InMemoryNotifications, ManualScheduler) {
        let board = BoardSession(store: InMemoryBoardStore(), now: { clock.now }, calendar: calendar)
        await board.load()
        let notifications = InMemoryNotifications()
        let scheduler = ManualScheduler()
        let session = DueReminderSession(board: board, notifications: notifications, scheduler: scheduler, config: config,
                                         now: { clock.now }, calendar: calendar)
        return (session, board, notifications, scheduler)
    }

    private func addCard(_ board: BoardSession, _ title: String, column: Int = 0, due: Date) async throws {
        await board.addCard(title: title, to: board.columns[column].id)
        var card = try XCTUnwrap(board.cards.first { $0.title == title })
        card.dueDate = due
        await board.updateCard(card)
    }

    func testRefreshSchedulesOneTimerForTheEarliestFire() async throws {
        let clock = Clock(date(12, 9, 7))
        let (session, board, _, scheduler) = await makeSession(clock: clock)
        try await addCard(board, "A", due: date(12, 11, 10))
        try await addCard(board, "B", due: date(12, 10, 10))
        session.refresh()
        session.refresh()
        XCTAssertEqual(scheduler.pending.count, 1)
        XCTAssertEqual(scheduler.pending[0].delay, .seconds(26 * 3600))
        XCTAssertEqual(session.nextFireDate, date(12, 10, 9))
    }

    func testFirePostsOnceGroupedThenSchedulesNext() async throws {
        let clock = Clock(date(12, 9, 7))
        let (session, board, notifications, scheduler) = await makeSession(clock: clock)
        try await addCard(board, "A", due: date(12, 9, 10))
        try await addCard(board, "B", due: date(12, 9, 11))
        try await addCard(board, "C", due: date(12, 10, 11))
        session.refresh()
        clock.now = date(12, 9, 9)
        scheduler.pending.removeAll() // calling `fire` directly stands in for the timer firing
        await session.fire(at: date(12, 9, 9))
        XCTAssertEqual(notifications.posted.count, 1)
        XCTAssertEqual(notifications.posted[0].body, "2 tasks due today: A, B")
        XCTAssertEqual(notifications.posted[0].identifier, "freya.due.2026-12-09")
        session.refresh()
        XCTAssertEqual(session.nextFireDate, date(12, 10, 9))
        XCTAssertEqual(scheduler.pending.count, 1)
    }

    func testDoneCardIsNotNotifiedAndDeniedPermissionPostsNothing() async throws {
        let clock = Clock(date(12, 9, 7))
        let (session, board, notifications, scheduler) = await makeSession(clock: clock)
        try await addCard(board, "Finished", column: 2, due: date(12, 9, 10))
        session.refresh()
        XCTAssertTrue(scheduler.pending.isEmpty)
        try await addCard(board, "Open", due: date(12, 9, 10))
        notifications.allowed = false
        session.refresh()
        clock.now = date(12, 9, 9)
        await session.fire(at: date(12, 9, 9))
        XCTAssertTrue(notifications.posted.isEmpty)
        XCTAssertNil(session.nextFireDate)
    }

    func testTimerClosureTriggersFireAndDisablingCancels() async throws {
        let clock = Clock(date(12, 9, 7))
        var config = RemindersConfig()
        let (session, board, notifications, scheduler) = await makeSession(clock: clock, config: { config })
        try await addCard(board, "A", due: date(12, 9, 10))
        session.refresh()
        clock.now = date(12, 9, 9)
        let work = try XCTUnwrap(scheduler.pending.first?.work)
        work()
        for _ in 0..<20 where notifications.posted.isEmpty { await Task.yield() }
        XCTAssertEqual(notifications.posted.count, 1)

        try await addCard(board, "B", due: date(12, 10, 10))
        session.refresh()
        XCTAssertEqual(scheduler.pending.count, 1)
        config.enabled = false
        session.refresh()
        XCTAssertTrue(scheduler.pending.isEmpty)
    }

    func testBoardHookFiresOnCardChanges() async throws {
        let board = BoardSession(store: InMemoryBoardStore(), calendar: calendar)
        await board.load()
        var count = 0
        board.onCardsChanged = { count += 1 }
        await board.addCard(title: "A", to: board.columns[0].id)
        XCTAssertGreaterThan(count, 0)
    }
}
