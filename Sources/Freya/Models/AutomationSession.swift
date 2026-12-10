import Foundation
import Observation

/// Where an automation's result can go, as closures so the session stays free of the Slack client, the
/// board and the chat. `AppDelegate` builds the real ones; tests use `.none` or their own.
struct AutomationDeliveryPorts {
    var postSlack: (_ text: String, _ channel: String?) async throws -> Void
    var addCard: (_ columnID: UUID, _ title: String, _ notes: String) async -> Void
    /// `context` is what the chat model should remember about how the answer was produced (nil = nothing).
    var appendChat: (_ text: String, _ context: String?) -> Void
    var keepChatContext: () -> Bool
    var defaultSlackChannel: () -> String?

    static let none = AutomationDeliveryPorts(
        postSlack: { _, _ in }, addCard: { _, _, _ in }, appendChat: { _, _ in }, keepChatContext: { true },
        defaultSlackChannel: { nil })
}

/// Use cases of automations: CRUD, scheduling and running. Exactly one one-shot timer is armed, for the
/// earliest next fire among the enabled automations, and it is re-planned after every change, run and wake.
/// Local state is updated first and then persisted; if the store fails, `errorMessage` is set and the state
/// is re-read from the store.
@Observable
@MainActor
final class AutomationSession {
    private(set) var automations: [Automation] = []
    private(set) var isLoaded = false
    private(set) var errorMessage: String?
    private(set) var runningIDs: Set<UUID> = []
    /// The last run of each automation, in memory only: for the details sheet and for follow-up questions.
    private(set) var traces: [UUID: AutomationRunTrace] = [:]

    /// How far back `systemDidWake` looks for missed fires.
    static let catchUpWindow: TimeInterval = 12 * 3600
    private static let notificationBodyLimit = 300

    @ObservationIgnored private let store: any AutomationStore
    @ObservationIgnored private let runner: any AutomationRunning
    @ObservationIgnored private let tools: any AIToolRunning
    @ObservationIgnored private let notifications: any NotificationPort
    @ObservationIgnored private let scheduler: any SchedulerPort
    @ObservationIgnored private let delivery: AutomationDeliveryPorts
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let makeID: () -> UUID
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private var cancelTimer: (() -> Void)?
    @ObservationIgnored private var planned: [UUID: Date] = [:]
    @ObservationIgnored private var notificationsAllowed: Bool?
    @ObservationIgnored private var background: [UUID: Task<Void, Never>] = [:]

    init(store: any AutomationStore, runner: any AutomationRunning, tools: any AIToolRunning, notifications: any NotificationPort,
         scheduler: any SchedulerPort, delivery: AutomationDeliveryPorts, now: @escaping () -> Date = Date.init,
         makeID: @escaping () -> UUID = UUID.init, calendar: Calendar = .current) {
        self.store = store
        self.runner = runner
        self.tools = tools
        self.notifications = notifications
        self.scheduler = scheduler
        self.delivery = delivery
        self.now = now
        self.makeID = makeID
        self.calendar = calendar
    }

    // MARK: - Loading and CRUD

    func load() async {
        do {
            automations = try await store.automations()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoaded = true
        reschedule()
    }

    /// A new manual automation with a fresh id that sends a notification. Not saved until `add`.
    func draft(title: String) -> Automation {
        let date = now()
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return Automation(id: makeID(), title: trimmed, schedule: .manual, action: .reminder(text: trimmed),
                          deliveries: [.notification], toolPolicy: .readOnly, projectID: nil, isEnabled: true, shortcutName: nil,
                          lastRunAt: nil, lastResult: nil, lastError: nil, createdAt: date, updatedAt: date)
    }

    func add(_ automation: Automation) async {
        guard var clean = normalised(automation) else { return }
        if automations.contains(where: { $0.id == clean.id }) {
            await update(clean)
            return
        }
        clean.updatedAt = now()
        automations.append(clean)
        await persist { try await $0.save(clean) }
    }

    func update(_ automation: Automation) async {
        guard var clean = normalised(automation), let index = automations.firstIndex(where: { $0.id == clean.id }) else { return }
        clean.createdAt = automations[index].createdAt
        clean.updatedAt = now()
        automations[index] = clean
        await persist { try await $0.save(clean) }
    }

    func delete(id: UUID) async {
        guard automations.contains(where: { $0.id == id }) else { return }
        automations.removeAll { $0.id == id }
        await persist { try await $0.deleteAutomation(id: id) }
    }

    func setEnabled(id: UUID, _ on: Bool) async {
        guard var automation = automations.first(where: { $0.id == id }), automation.isEnabled != on else { return }
        automation.isEnabled = on
        await update(automation)
    }

    /// The next time `automation` fires, or `nil` when it is disabled, manual or finished.
    func nextFire(of automation: Automation) -> Date? {
        guard automation.isEnabled else { return nil }
        return automation.schedule.nextFire(after: now(), calendar: calendar)
    }

    // MARK: - Scheduling

    /// Cancels the timer. Runs in flight finish.
    func stop() {
        cancelTimer?()
        cancelTimer = nil
        planned = [:]
    }

    /// After sleep: runs once every enabled scheduled automation whose fire time was missed in the last 12 hours,
    /// then re-plans the timer.
    func systemDidWake() {
        cancelTimer?()
        cancelTimer = nil
        track { await $0.catchUp() }
    }

    /// Waits for runs started by the timer or by `systemDidWake`. For tests.
    func waitUntilIdle() async {
        while let (key, task) = background.first {
            await task.value
            background[key] = nil
        }
    }

    private func track(_ work: @escaping @MainActor (AutomationSession) async -> Void) {
        let key = makeID()
        background[key] = Task { [weak self] in
            guard let self else { return }
            await work(self)
            self.background[key] = nil
        }
    }

    private func catchUp() async {
        let current = now()
        let windowStart = current.addingTimeInterval(-Self.catchUpWindow)
        let missed = automations.filter { automation in
            guard automation.isEnabled else { return false }
            let start = max(windowStart, automation.lastRunAt ?? automation.createdAt)
            guard let fire = automation.schedule.nextFire(after: start, calendar: calendar) else { return false }
            return fire <= current
        }
        for automation in missed { await runNow(id: automation.id) }
        reschedule()
    }

    private func reschedule() {
        cancelTimer?()
        cancelTimer = nil
        let current = now()
        planned = [:]
        for automation in automations where automation.isEnabled {
            if let fire = automation.schedule.nextFire(after: current, calendar: calendar) { planned[automation.id] = fire }
        }
        guard let earliest = planned.values.min() else { return }
        let delay = max(0, earliest.timeIntervalSince(current))
        cancelTimer = scheduler.schedule(after: .seconds(delay)) { [weak self] in self?.timerFired() }
    }

    private func timerFired() {
        cancelTimer = nil
        track { await $0.runDue() }
    }

    private func runDue() async {
        let current = now()
        let due = planned.filter { $0.value <= current }.sorted { ($0.value, $0.key.uuidString) < ($1.value, $1.key.uuidString) }
        for (id, _) in due { await runNow(id: id) }
        reschedule()
    }

    // MARK: - Running

    /// Runs the automation now, whatever its schedule, delivers the result and records it.
    @discardableResult
    func runNow(id: UUID, parameters: [String: String] = [:]) async -> AIToolResult {
        guard let automation = automations.first(where: { $0.id == id }) else { return .failure("Automation not found.") }
        guard !runningIDs.contains(id) else { return .failure("\"\(automation.title)\" is already running.") }
        runningIDs.insert(id)
        let recorder = AutomationRunRecorder(title: automation.title, startedAt: now(), policy: automation.toolPolicy)
        let result = await execute(automation, parameters: parameters, recorder: recorder)
        if result.isError { recorder.trace.error = result.text } else { recorder.trace.finalText = result.text }
        traces[id] = recorder.trace
        let deliveryErrors = await deliver(result, for: automation)
        await record(result, deliveryErrors: deliveryErrors, id: id)
        runningIDs.remove(id)
        reschedule()
        return result
    }

    private func execute(_ automation: Automation, parameters: [String: String], recorder: AutomationRunRecorder) async -> AIToolResult {
        switch automation.action {
        case .reminder(let text):
            recorder.trace.prompt = text
            return .ok(text)
        case .prompt(let text):
            do {
                let prompt = AutomationParameter.resolve(prompt: text, parameters: automation.parameters, overrides: parameters)
                return .ok(try await runner.run(prompt: prompt, policy: automation.toolPolicy, projectID: automation.projectID,
                                                allowedTools: automation.allowedTools, recorder: recorder))
            } catch {
                return .failure(error.localizedDescription)
            }
        case .tool(let name, let argumentsJSON):
            if automation.toolPolicy != .all, let spec = tools.tools.first(where: { $0.name == name }), !spec.readOnly {
                return .failure("Tool \"\(name)\" changes data and this automation is read-only. Allow all tools to run it.")
            }
            recorder.trace.prompt = "Run tool \(name) \(argumentsJSON)"
            let result = await tools.call(name: name, argumentsJSON: argumentsJSON)
            recorder.trace.steps.append(.init(name: name, argumentsJSON: argumentsJSON, result: result.text, isError: result.isError, blocked: false))
            return result
        }
    }

    /// Every tool a run could be given, for the editor's tool picker.
    var availableTools: [AIToolSpec] { tools.tools }

    func trace(for id: UUID) -> AutomationRunTrace? { traces[id] }

    /// Delivers to every target; one failing never blocks the others. Returns the failures.
    private func deliver(_ result: AIToolResult, for automation: Automation) async -> [String] {
        var errors: [String] = []
        for target in automation.deliveries {
            switch target {
            case .notification:
                if notificationsAllowed == nil { notificationsAllowed = await notifications.requestAuthorization() }
                if notificationsAllowed == true {
                    let body = result.isError ? "Failed: \(result.text)" : result.text
                    await notifications.post(title: automation.title, body: trimmed(body), identifier: "automation-\(automation.id.uuidString)",
                                              route: automation.deliveries.contains(.chat) ? .chat : .automations)
                } else {
                    errors.append("Notifications are not allowed.")
                }
            case .slack(let channel):
                guard !result.isError else { continue }
                do {
                    try await delivery.postSlack("*\(automation.title)*\n\(result.text)", channel ?? delivery.defaultSlackChannel())
                } catch {
                    errors.append("Slack: \(error.localizedDescription)")
                }
            case .card(let columnID):
                if !result.isError { await delivery.addCard(columnID, automation.title, result.text) }
            case .chat:
                if !result.isError {
                    let context = delivery.keepChatContext() ? traces[automation.id]?.chatContext() : nil
                    delivery.appendChat("\(automation.title)\n\n\(result.text)", context)
                }
            }
        }
        return errors
    }

    /// Stores last run, result and error; a `.once` automation disables itself.
    private func record(_ result: AIToolResult, deliveryErrors: [String], id: UUID) async {
        guard let index = automations.firstIndex(where: { $0.id == id }) else { return }
        let date = now()
        var updated = automations[index]
        updated.lastRunAt = date
        if result.isError {
            updated.lastError = ([result.text] + deliveryErrors).joined(separator: "\n")
        } else {
            updated.lastResult = result.text
            updated.lastError = deliveryErrors.isEmpty ? nil : deliveryErrors.joined(separator: "\n")
        }
        if case .once = updated.schedule { updated.isEnabled = false }
        updated.updatedAt = date
        automations[index] = updated
        await persist(reschedules: false) { try await $0.save(updated) }
    }

    // MARK: - Helpers

    private func trimmed(_ text: String) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count > Self.notificationBodyLimit else { return clean }
        return String(clean.prefix(Self.notificationBodyLimit - 1)) + "…"
    }

    private func normalised(_ automation: Automation) -> Automation? {
        let title = automation.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        var clean = automation
        clean.title = title
        let shortcut = automation.shortcutName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        clean.shortcutName = shortcut.isEmpty ? nil : shortcut
        return clean
    }

    private func persist(reschedules: Bool = true, _ work: (any AutomationStore) async throws -> Void) async {
        do {
            try await work(store)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            if let stored = try? await store.automations() { automations = stored }
        }
        if reschedules { reschedule() }
    }
}
