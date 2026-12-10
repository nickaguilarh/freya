import Foundation

/// Editable state of the automation editor, kept apart from the view so the view stays small.
struct AutomationForm {
    enum ScheduleKind: String, CaseIterable { case manual = "Manual", once = "Once at", daily = "Daily" }
    enum ActionKind: String, CaseIterable { case reminder = "Reminder text", prompt = "AI prompt", tool = "Run a tool" }

    var base: Automation
    var scheduleKind = ScheduleKind.manual
    var onceDate = Date().addingTimeInterval(3600)
    var time = AutomationForm.date(hour: 9, minute: 0)
    var weekdays: Set<Int> = [2, 3, 4, 5, 6]
    var actionKind = ActionKind.reminder
    var text = ""
    var toolName = ""
    var toolArguments = "{}"
    var notify = false
    var slack = false
    var slackChannel = ""
    var chat = false
    var cardColumn: UUID?
    var shortcut = ""

    init(_ automation: Automation) {
        base = automation
        shortcut = automation.shortcutName ?? ""
        switch automation.schedule {
        case .manual: break
        case .once(let date): (scheduleKind, onceDate) = (.once, date)
        case .daily(let hour, let minute, let days):
            (scheduleKind, time, weekdays) = (.daily, Self.date(hour: hour, minute: minute), days)
        }
        switch automation.action {
        case .reminder(let value): text = value
        case .prompt(let value): (actionKind, text) = (.prompt, value)
        case .tool(let name, let json): (actionKind, toolName, toolArguments) = (.tool, name, json)
        }
        for delivery in automation.deliveries { apply(delivery) }
    }

    private mutating func apply(_ delivery: AutomationDelivery) {
        switch delivery {
        case .notification: notify = true
        case .slack(let channel): (slack, slackChannel) = (true, channel ?? "")
        case .card(let id): cardColumn = id
        case .chat: chat = true
        }
    }

    var built: Automation {
        var result = base
        result.schedule = schedule
        switch actionKind {
        case .reminder: result.action = .reminder(text: text)
        case .prompt: result.action = .prompt(text: text)
        case .tool:
            result.action = .tool(name: toolName.trimmingCharacters(in: .whitespaces), argumentsJSON: toolArguments)
        }
        if actionKind != .prompt {
            result.toolPolicy = .readOnly
            result.parameters = []
            result.allowedTools = nil
        }
        result.deliveries = deliveries
        result.parameters = base.parameters.compactMap { parameter in
            let name = parameter.name.trimmingCharacters(in: .whitespaces).lowercased()
            return name.isEmpty ? nil : AutomationParameter(name: name, value: parameter.value, note: parameter.note)
        }
        let trimmed = shortcut.trimmingCharacters(in: .whitespaces)
        result.shortcutName = trimmed.isEmpty ? nil : AutomationScheduleDescription.sanitizedShortcutName(trimmed)
        return result
    }

    var issues: [String] {
        var found = AutomationScheduleDescription.issues(of: built)
        let trimmed = shortcut.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty, AutomationScheduleDescription.sanitizedShortcutName(trimmed).isEmpty {
            found.append("Shortcut name: use letters or digits.")
        }
        let names = base.parameters.map { $0.name.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        if let bad = names.first(where: { !AutomationParameter.isValid(name: $0) }) {
            found.append("Parameter \"\(bad)\": use lowercase letters, digits and _, starting with a letter.")
        }
        if Set(names).count != names.count { found.append("Two parameters have the same name.") }
        if actionKind == .prompt, let allowed = base.allowedTools {
            if allowed.isEmpty { found.append("Pick at least one tool, or switch Tools back to Read-only.") }
        }
        if scheduleKind == .once, onceDate <= Date() { found.append("Pick a date in the future.") }
        return found
    }

    private var schedule: AutomationSchedule {
        switch scheduleKind {
        case .manual: return .manual
        case .once: return .once(onceDate)
        case .daily:
            let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
            return .daily(hour: parts.hour ?? 9, minute: parts.minute ?? 0, weekdays: weekdays)
        }
    }

    private var deliveries: [AutomationDelivery] {
        var result: [AutomationDelivery] = []
        if notify { result.append(.notification) }
        if slack {
            let channel = slackChannel.trimmingCharacters(in: .whitespaces)
            result.append(.slack(channel: channel.isEmpty ? nil : channel))
        }
        if let cardColumn { result.append(.card(columnID: cardColumn)) }
        if chat { result.append(.chat) }
        return result
    }

    static func date(hour: Int, minute: Int) -> Date {
        Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date()
    }
}
