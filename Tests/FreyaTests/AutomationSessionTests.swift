import XCTest

@MainActor
private final class ManualScheduler: SchedulerPort {
    struct Timer {
        var delay: Duration
        var work: @MainActor () -> Void
        var cancelled = false
    }

    private(set) var timers: [Timer] = []

    var live: [Timer] { timers.filter { !$0.cancelled } }

    func schedule(after delay: Duration, _ work: @escaping @MainActor () -> Void) -> () -> Void {
        timers.append(Timer(delay: delay, work: work))
        let index = timers.count - 1
        return { [weak self] in
            MainActor.assumeIsolated { self?.timers[index].cancelled = true }
        }
    }

    func fire() {
        guard let index = timers.lastIndex(where: { !$0.cancelled }) else { return }
        timers[index].cancelled = true
        timers[index].work()
    }
}

@MainActor
private final class FakeTools: AIToolRunning {
    var tools: [AIToolSpec] = [
        AIToolSpec(name: "read_it", description: "", inputSchemaJSON: "{}", readOnly: true),
        AIToolSpec(name: "write_it", description: "", inputSchemaJSON: "{}", readOnly: false)
    ]
    private(set) var calls: [String] = []

    func call(name: String, argumentsJSON: String) async -> AIToolResult {
        calls.append(name)
        return .ok("tool \(name) \(argumentsJSON)")
    }
}

private struct Boom: LocalizedError {
    var errorDescription: String? { "boom" }
}

@MainActor
private final class Recorder {
    var slack: [(text: String, channel: String?)] = []
    var cards: [(column: UUID, title: String, notes: String)] = []
    var chat: [String] = []
    var slackError: Error?
    var defaultChannel: String? = "#general"

    var ports: AutomationDeliveryPorts {
        AutomationDeliveryPorts(
            postSlack: { [unowned self] text, channel in
                if let slackError { throw slackError }
                slack.append((text, channel))
            },
            addCard: { [unowned self] column, title, notes in cards.append((column, title, notes)) },
            appendChat: { [unowned self] text, _ in chat.append(text) },
            keepChatContext: { true },
            defaultSlackChannel: { [unowned self] in defaultChannel })
    }
}

@MainActor
final class AutomationScheduleTests: XCTestCase {
    private func calendar(_ zone: String = "UTC") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0, zone: String = "UTC") -> Date {
        calendar(zone).date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    func testManualNeverFires() {
        XCTAssertNil(AutomationSchedule.manual.nextFire(after: date(2024, 1, 1), calendar: calendar()))
    }

    func testOnceInThePastHasNoNextFire() {
        let when = date(2024, 1, 1, 9)
        XCTAssertNil(AutomationSchedule.once(when).nextFire(after: date(2024, 1, 1, 10), calendar: calendar()))
        XCTAssertEqual(AutomationSchedule.once(when).nextFire(after: date(2024, 1, 1, 8), calendar: calendar()), when)
    }

    func testDailyEveryDayRollsToTomorrowAfterTheTime() {
        let schedule = AutomationSchedule.daily(hour: 9, minute: 0, weekdays: [])
        XCTAssertEqual(schedule.nextFire(after: date(2024, 1, 3, 8), calendar: calendar()), date(2024, 1, 3, 9))
        XCTAssertEqual(schedule.nextFire(after: date(2024, 1, 3, 9), calendar: calendar()), date(2024, 1, 4, 9))
    }

    func testDailyWeekdaysSkipsToTheNextMatchingDay() {
        // 2024-01-03 is a Wednesday; weekday 2 is Monday.
        let monday = AutomationSchedule.daily(hour: 9, minute: 30, weekdays: [2])
        XCTAssertEqual(monday.nextFire(after: date(2024, 1, 3, 12), calendar: calendar()), date(2024, 1, 8, 9, 30))
        let friday = AutomationSchedule.daily(hour: 17, minute: 0, weekdays: [6])
        XCTAssertEqual(friday.nextFire(after: date(2024, 1, 3, 12), calendar: calendar()), date(2024, 1, 5, 17))
    }

    func testDailyKeepsWallClockTimeAcrossDST() {
        let zone = "America/New_York"
        let schedule = AutomationSchedule.daily(hour: 9, minute: 0, weekdays: [])
        // Spring forward on 2024-03-10: 9:00 is 14:00 UTC before and 13:00 UTC after.
        let next = schedule.nextFire(after: date(2024, 3, 9, 10, zone: zone), calendar: calendar(zone))
        XCTAssertEqual(next, date(2024, 3, 10, 9, zone: zone))
        XCTAssertEqual(next, date(2024, 3, 10, 13))
    }
}

@MainActor
final class AutomationSessionTests: XCTestCase {
    private var clock = Date(timeIntervalSince1970: 1_704_258_000) // 2024-01-03 05:00 UTC (a Wednesday)
    private let store = InMemoryAutomationStore()
    private let runner = InMemoryAutomationRunner()
    private let tools = FakeTools()
    private let notifications = InMemoryNotifications()
    private let scheduler = ManualScheduler()
    private let recorder = Recorder()

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 3) -> Date {
        calendar.date(from: DateComponents(year: 2024, month: 1, day: day, hour: hour, minute: minute))!
    }

    private func makeSession() -> AutomationSession {
        AutomationSession(store: store, runner: runner, tools: tools, notifications: notifications, scheduler: scheduler,
                          delivery: recorder.ports, now: { [unowned self] in clock }, calendar: calendar)
    }

    private func make(_ session: AutomationSession, _ title: String, schedule: AutomationSchedule = .manual,
                      action: AutomationAction? = nil, deliveries: [AutomationDelivery] = [.notification],
                      policy: ToolPolicy = .readOnly, created: Date? = nil) async -> Automation {
        var automation = session.draft(title: title)
        automation.schedule = schedule
        if let action { automation.action = action }
        automation.deliveries = deliveries
        automation.toolPolicy = policy
        if let created { automation.createdAt = created }
        await session.add(automation)
        return automation
    }

    func testDraftDefaults() {
        let draft = makeSession().draft(title: "  Stretch ")
        XCTAssertEqual(draft.title, "Stretch")
        XCTAssertEqual(draft.schedule, .manual)
        XCTAssertEqual(draft.action, .reminder(text: "Stretch"))
        XCTAssertEqual(draft.deliveries, [.notification])
        XCTAssertEqual(draft.toolPolicy, .readOnly)
        XCTAssertTrue(draft.isEnabled)
    }

    func testBlankTitleIsIgnoredAndCRUDPersists() async throws {
        let session = makeSession()
        await session.add(session.draft(title: "   "))
        XCTAssertTrue(session.automations.isEmpty)
        var automation = await make(session, "A")
        automation.title = "B"
        await session.update(automation)
        var stored = try await store.automations()
        XCTAssertEqual(stored.map(\.title), ["B"])
        await session.setEnabled(id: automation.id, false)
        stored = try await store.automations()
        XCTAssertEqual(stored.first?.isEnabled, false)
        await session.delete(id: automation.id)
        stored = try await store.automations()
        XCTAssertTrue(stored.isEmpty)
        XCTAssertTrue(session.automations.isEmpty)
    }

    func testSchedulesOneTimerForTheEarliestEnabledAutomation() async {
        let session = makeSession()
        _ = await make(session, "nine", schedule: .daily(hour: 9, minute: 0, weekdays: []))
        _ = await make(session, "eight", schedule: .daily(hour: 8, minute: 0, weekdays: []))
        let off = await make(session, "six", schedule: .daily(hour: 6, minute: 0, weekdays: []))
        await session.setEnabled(id: off.id, false)
        _ = await make(session, "manual")
        XCTAssertEqual(scheduler.live.count, 1)
        XCTAssertEqual(scheduler.live.first?.delay, .seconds(3 * 3600))
    }

    func testARunKeepsItsTraceForInspection() async throws {
        let session = makeSession()
        let item = await make(session, "Prompted", action: .prompt(text: "Reply in the thread"), deliveries: [.notification])
        await session.runNow(id: item.id)
        let trace = try XCTUnwrap(session.trace(for: item.id))
        XCTAssertEqual(trace.title, "Prompted")
        XCTAssertEqual(trace.prompt, "Reply in the thread")
        XCTAssertNotNil(trace.finalText)
        XCTAssertNil(trace.error)
    }

    func testNotificationRouteFollowsTheDeliveries() async throws {
        let session = makeSession()
        let plain = await make(session, "plain", deliveries: [.notification])
        let chat = await make(session, "chat", deliveries: [.notification, .chat])
        await session.runNow(id: plain.id)
        await session.runNow(id: chat.id)
        await session.waitUntilIdle()
        XCTAssertEqual(notifications.routes["automation-\(plain.id.uuidString)"], .automations)
        XCTAssertEqual(notifications.routes["automation-\(chat.id.uuidString)"], .chat)
    }

    func testTimerRunsTheDueAutomationAndPlansTheNext() async throws {
        let session = makeSession()
        let eight = await make(session, "eight", schedule: .daily(hour: 8, minute: 0, weekdays: []))
        _ = await make(session, "nine", schedule: .daily(hour: 9, minute: 0, weekdays: []))
        clock = at(8)
        scheduler.fire()
        await session.waitUntilIdle()
        XCTAssertEqual(notifications.posted.map(\.title), ["eight"])
        XCTAssertEqual(session.automations.first { $0.id == eight.id }?.lastRunAt, at(8))
        XCTAssertEqual(scheduler.live.count, 1)
        XCTAssertEqual(scheduler.live.first?.delay, .seconds(3600))
    }

    func testStopCancelsTheTimer() async {
        let session = makeSession()
        _ = await make(session, "eight", schedule: .daily(hour: 8, minute: 0, weekdays: []))
        session.stop()
        XCTAssertTrue(scheduler.live.isEmpty)
    }

    func testNextFireIsNilWhenDisabled() async {
        let session = makeSession()
        let automation = await make(session, "x", schedule: .daily(hour: 8, minute: 0, weekdays: []))
        XCTAssertEqual(session.nextFire(of: automation), at(8))
        var off = automation
        off.isEnabled = false
        XCTAssertNil(session.nextFire(of: off))
    }

    func testReminderDeliversToEveryTarget() async {
        let session = makeSession()
        let column = UUID()
        let automation = await make(session, "Water", action: .reminder(text: "Drink"),
                                    deliveries: [.notification, .slack(channel: nil), .slack(channel: "#ops"), .card(columnID: column), .chat])
        let result = await session.runNow(id: automation.id)
        XCTAssertEqual(result, .ok("Drink"))
        XCTAssertEqual(notifications.posted.map(\.body), ["Drink"])
        XCTAssertEqual(recorder.slack.map(\.channel), ["#general", "#ops"])
        XCTAssertEqual(recorder.slack.first?.text, "*Water*\nDrink")
        XCTAssertEqual(recorder.cards.first?.column, column)
        XCTAssertEqual(recorder.cards.first?.title, "Water")
        XCTAssertEqual(recorder.cards.first?.notes, "Drink")
        XCTAssertEqual(recorder.chat.count, 1)
    }

    func testPromptUsesTheRunnerWithPolicyAndProject() async {
        let session = makeSession()
        let project = UUID()
        var automation = session.draft(title: "Digest")
        automation.action = .prompt(text: "summarise")
        automation.toolPolicy = .all
        automation.projectID = project
        await session.add(automation)
        runner.reply = "the digest"
        let result = await session.runNow(id: automation.id)
        XCTAssertEqual(result, .ok("the digest"))
        XCTAssertEqual(runner.calls.first?.prompt, "summarise")
        XCTAssertEqual(runner.calls.first?.policy, .all)
        XCTAssertEqual(runner.calls.first?.projectID, project)
        let saved = session.automations.first
        XCTAssertEqual(saved?.lastResult, "the digest")
        XCTAssertNil(saved?.lastError)
    }

    func testToolActionRunsAReadOnlyToolAndRefusesAWritingOneUnderReadOnlyPolicy() async {
        let session = makeSession()
        let read = await make(session, "r", action: .tool(name: "read_it", argumentsJSON: "{}"))
        let readResult = await session.runNow(id: read.id)
        XCTAssertEqual(readResult, .ok("tool read_it {}"))

        let write = await make(session, "w", action: .tool(name: "write_it", argumentsJSON: "{}"))
        let refused = await session.runNow(id: write.id)
        XCTAssertTrue(refused.isError)
        XCTAssertEqual(tools.calls, ["read_it"])
        XCTAssertNotNil(session.automations.first { $0.id == write.id }?.lastError)

        let allowed = await make(session, "a", action: .tool(name: "write_it", argumentsJSON: "{}"), policy: .all)
        let ok = await session.runNow(id: allowed.id)
        XCTAssertFalse(ok.isError)
        XCTAssertEqual(tools.calls, ["read_it", "write_it"])
    }

    func testNotificationBodyIsTrimmedAndAuthorizationAsked() async {
        let session = makeSession()
        let long = String(repeating: "a", count: 1000)
        let automation = await make(session, "Long", action: .reminder(text: long))
        await session.runNow(id: automation.id)
        XCTAssertLessThanOrEqual(notifications.posted.first?.body.count ?? 999, 300)
    }

    func testFailuresAreRecordedAndOneDeliveryFailingDoesNotBlockTheOthers() async {
        let session = makeSession()
        recorder.slackError = Boom()
        let automation = await make(session, "x", deliveries: [.slack(channel: nil), .chat, .notification])
        await session.runNow(id: automation.id)
        XCTAssertEqual(recorder.chat.count, 1)
        XCTAssertEqual(notifications.posted.count, 1)
        XCTAssertTrue(session.automations.first?.lastError?.contains("boom") == true)
        let stored = try? await store.automations()
        XCTAssertEqual(stored?.first?.lastRunAt, clock)
        XCTAssertTrue(stored?.first?.lastError?.contains("boom") == true)

        runner.error = Boom()
        var prompt = session.draft(title: "p")
        prompt.action = .prompt(text: "go")
        prompt.deliveries = [.chat]
        await session.add(prompt)
        let result = await session.runNow(id: prompt.id)
        XCTAssertEqual(result, .failure("boom"))
        XCTAssertEqual(recorder.chat.count, 1)
        XCTAssertEqual(session.automations.first { $0.id == prompt.id }?.lastError, "boom")
    }

    func testOnceDisablesItselfAfterRunning() async {
        let session = makeSession()
        let automation = await make(session, "once", schedule: .once(at(8)))
        clock = at(8)
        scheduler.fire()
        await session.waitUntilIdle()
        XCTAssertEqual(session.automations.first { $0.id == automation.id }?.isEnabled, false)
        XCTAssertTrue(scheduler.live.isEmpty)
    }

    func testNeverRunsConcurrentlyWithItself() async {
        let gate = GatedRunner()
        let session = AutomationSession(store: store, runner: gate, tools: tools, notifications: notifications, scheduler: scheduler,
                                        delivery: .none, now: { [unowned self] in clock }, calendar: calendar)
        var automation = session.draft(title: "slow")
        automation.action = .prompt(text: "x")
        await session.add(automation)
        let first = Task { await session.runNow(id: automation.id) }
        while !session.runningIDs.contains(automation.id) { await Task.yield() }
        let second = await session.runNow(id: automation.id)
        XCTAssertTrue(second.isError)
        gate.open()
        let firstResult = await first.value
        XCTAssertEqual(firstResult, .ok("done"))
        XCTAssertEqual(gate.count, 1)
        XCTAssertTrue(session.runningIDs.isEmpty)
    }

    func testWakeRunsAMissedFireOnceWithinTwelveHours() async {
        let session = makeSession()
        let automation = await make(session, "nine", schedule: .daily(hour: 9, minute: 0, weekdays: []), created: at(0, day: 1))
        clock = at(11)
        session.systemDidWake()
        await session.waitUntilIdle()
        XCTAssertEqual(notifications.posted.count, 1)
        XCTAssertEqual(session.automations.first { $0.id == automation.id }?.lastRunAt, at(11))
        session.systemDidWake()
        await session.waitUntilIdle()
        XCTAssertEqual(notifications.posted.count, 1, "already ran since the missed fire")
        XCTAssertEqual(scheduler.live.count, 1)
    }

    func testWakeIgnoresFiresOlderThanTwelveHoursAndDisabledAutomations() async {
        let session = makeSession()
        _ = await make(session, "nine", schedule: .daily(hour: 9, minute: 0, weekdays: []), created: at(0, day: 1))
        let off = await make(session, "eight", schedule: .daily(hour: 8, minute: 0, weekdays: []), created: at(0, day: 1))
        await session.setEnabled(id: off.id, false)
        clock = at(23)
        session.systemDidWake()
        await session.waitUntilIdle()
        XCTAssertTrue(notifications.posted.isEmpty)
    }
}

@MainActor
private final class GatedRunner: AutomationRunning {
    private var continuation: CheckedContinuation<Void, Never>?
    private var opened = false
    private(set) var count = 0

    func run(prompt: String, policy: ToolPolicy, projectID: UUID?) async throws -> String {
        count += 1
        if !opened { await withCheckedContinuation { continuation = $0 } }
        return "done"
    }

    func open() {
        opened = true
        continuation?.resume()
        continuation = nil
    }
}
