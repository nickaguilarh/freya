import Foundation

/// One notification to show: every card that is due (or overdue) around `fireDate`.
struct DueReminder: Equatable {
    var fireDate: Date
    var dueToday: [BoardCard] = []
    var dueTomorrow: [BoardCard] = []
    var overdue: [BoardCard] = []

    var cards: [BoardCard] { dueToday + dueTomorrow + overdue }

    /// Stable per day, so a later notification of the same day replaces this one.
    func identifier(calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: fireDate)
        return String(format: "freya.due.%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    var title: String { "Tasks due" }

    /// "3 tasks due today: A, B, C", one line per group.
    var body: String {
        [(dueToday, "due today"), (dueTomorrow, "due tomorrow"), (overdue, "overdue")]
            .filter { !$0.0.isEmpty }
            .map { cards, label in
                let names = cards.prefix(5).map(\.title).joined(separator: ", ")
                let more = cards.count > 5 ? " and \(cards.count - 5) more" : ""
                return "\(cards.count) \(cards.count == 1 ? "task" : "tasks") \(label): \(names)\(more)"
            }
            .joined(separator: "\n")
    }
}

/// Pure computation of the upcoming reminders. No clock, no timers, no I/O.
enum DueReminderPlanner {
    /// The pending reminders sorted by fire date. Cards in a `doneColumnIDs` column or without a due date are skipped.
    /// Reminders never fire before `now`. A card overdue (due day before today) that is not in `alreadyReminded`
    /// gets one reminder at the next configured time.
    static func upcoming(cards: [BoardCard], doneColumnIDs: Set<UUID>, config: RemindersConfig, now: Date, calendar: Calendar,
                         alreadyReminded: Set<UUID> = []) -> [DueReminder] {
        guard config.enabled else { return [] }
        var byFire: [Date: DueReminder] = [:]
        let today = calendar.startOfDay(for: now)
        var nextTime = time(on: today, config: config, calendar: calendar)
        if let candidate = nextTime, candidate < now {
            nextTime = calendar.date(byAdding: .day, value: 1, to: today).flatMap { time(on: $0, config: config, calendar: calendar) }
        }

        for card in cards.sorted(by: { ($0.dueDate ?? .distantFuture, $0.position) < ($1.dueDate ?? .distantFuture, $1.position) }) {
            guard let due = card.dueDate, !doneColumnIDs.contains(card.columnID) else { continue }
            let dueDay = calendar.startOfDay(for: due)
            if dueDay < today {
                if !alreadyReminded.contains(card.id), let fire = nextTime { byFire[fire, default: DueReminder(fireDate: fire)].overdue.append(card) }
                continue
            }
            if let fire = time(on: dueDay, config: config, calendar: calendar), fire >= now {
                byFire[fire, default: DueReminder(fireDate: fire)].dueToday.append(card)
            }
            if config.remindDayBefore, let before = calendar.date(byAdding: .day, value: -1, to: dueDay),
               let fire = time(on: before, config: config, calendar: calendar), fire >= now {
                byFire[fire, default: DueReminder(fireDate: fire)].dueTomorrow.append(card)
            }
        }
        return byFire.values.sorted { $0.fireDate < $1.fireDate }
    }

    /// The configured time of day on the given day (DST gaps resolve to the next valid time).
    static func time(on day: Date, config: RemindersConfig, calendar: Calendar) -> Date? {
        calendar.date(bySettingHour: config.hour, minute: config.minute, second: 0, of: day, matchingPolicy: .nextTime)
    }
}

/// Use case: notify the user about cards that are due. Keeps exactly one one-shot timer, set for the earliest pending
/// reminder, and re-plans on `refresh()`. The composition root calls `refresh()` on launch, on settings changes, on
/// wake and from `BoardSession.onCardsChanged`.
@MainActor
final class DueReminderSession {
    private let board: BoardSession
    private let notifications: any NotificationPort
    private let scheduler: any SchedulerPort
    private let config: () -> RemindersConfig
    private let now: () -> Date
    private let calendar: Calendar

    private var cancelTimer: (() -> Void)?
    private var scheduledFor: Date?
    private var authorized: Bool?
    /// Fire dates already notified and cards already reminded, in memory only.
    private var notifiedFireDates: Set<Date> = []
    private var remindedCards: Set<UUID> = []

    init(board: BoardSession, notifications: any NotificationPort, scheduler: any SchedulerPort,
         config: @escaping () -> RemindersConfig, now: @escaping () -> Date = Date.init, calendar: Calendar = .current) {
        self.board = board
        self.notifications = notifications
        self.scheduler = scheduler
        self.config = config
        self.now = now
        self.calendar = calendar
    }

    /// The fire date the timer is set for, `nil` when nothing is pending.
    var nextFireDate: Date? { scheduledFor }

    /// Recomputes the pending reminders and sets one timer for the earliest.
    func refresh() {
        cancelTimer?()
        cancelTimer = nil
        scheduledFor = nil
        let current = now()
        notifiedFireDates = notifiedFireDates.filter { $0 >= calendar.startOfDay(for: current) }
        guard let next = pending(at: current).first else { return }
        scheduledFor = next.fireDate
        let delay = max(0, next.fireDate.timeIntervalSince(current))
        cancelTimer = scheduler.schedule(after: .seconds(delay)) { [weak self] in
            guard let self else { return }
            Task { await self.fire(at: next.fireDate) }
        }
    }

    /// Posts the reminder planned for `fireDate`, then plans the next one.
    func fire(at fireDate: Date) async {
        cancelTimer = nil
        scheduledFor = nil
        let reminder = plan(asOf: fireDate).first { $0.fireDate == fireDate }
        notifiedFireDates.insert(fireDate)
        if let reminder, !reminder.cards.isEmpty {
            remindedCards.formUnion(reminder.cards.map(\.id))
            if authorized == nil { authorized = await notifications.requestAuthorization() }
            if authorized == true {
                await notifications.post(title: reminder.title, body: reminder.body, identifier: reminder.identifier(calendar: calendar), route: .tasks)
            }
        }
        refresh()
    }

    private func pending(at date: Date) -> [DueReminder] {
        plan(asOf: date).filter { !notifiedFireDates.contains($0.fireDate) }
    }

    private func plan(asOf date: Date) -> [DueReminder] {
        let done = Set(board.allColumns.filter(\.isDone).map(\.id))
        return DueReminderPlanner.upcoming(cards: board.allCards, doneColumnIDs: done, config: config(), now: date, calendar: calendar,
                                           alreadyReminded: remindedCards)
    }
}
