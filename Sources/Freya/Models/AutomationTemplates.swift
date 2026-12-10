import Foundation

/// Starting points the "New automation" menu offers. Each builds on a fresh draft from the session,
/// so the id, dates and defaults stay the session's business.
enum AutomationTemplate: String, CaseIterable, Identifiable, Sendable {
    case dailyDraft, weeklySummary, standUpReminder, shortcut

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dailyDraft: "Daily draft"
        case .weeklySummary: "Weekly summary"
        case .standUpReminder: "Stand-up reminder"
        case .shortcut: "Shortcut"
        }
    }

    var blurb: String {
        switch self {
        case .dailyDraft: "Every weekday at 08:00: today's plan from Slack and yesterday's commits."
        case .weeklySummary: "Fridays at 17:00: what reached done this week."
        case .standUpReminder: "Weekdays at 09:30: a notification before the stand-up."
        case .shortcut: "Run on demand, also as an MCP tool."
        }
    }

    var symbol: String {
        switch self {
        case .dailyDraft: "sunrise"
        case .weeklySummary: "calendar.badge.checkmark"
        case .standUpReminder: "bell"
        case .shortcut: "bolt"
        }
    }

    private static let weekdays: Set<Int> = [2, 3, 4, 5, 6]

    /// Applies the template to `draft` (from `AutomationSession.draft(title:)`).
    func build(from draft: Automation) -> Automation {
        var automation = draft
        automation.title = title
        switch self {
        case .dailyDraft:
            automation.schedule = .daily(hour: 8, minute: 0, weekdays: Self.weekdays)
            automation.action = .prompt(text: "Review my Slack messages (using the available tools) and the commits "
                                        + "I made yesterday in the project's repositories, "
                                        + "and write today's plan as a short draft.")
            automation.deliveries = [.notification]
            automation.toolPolicy = .readOnly
        case .weeklySummary:
            automation.schedule = .daily(hour: 17, minute: 0, weekdays: [6])
            automation.action = .prompt(text: "Summarise what moved to done this week on the project's board, "
                                        + "plus the commits made in the project's repositories. "
                                        + "Keep it short, grouped by topic.")
            automation.deliveries = [.slack(channel: nil)]
            automation.toolPolicy = .readOnly
        case .standUpReminder:
            automation.schedule = .daily(hour: 9, minute: 30, weekdays: Self.weekdays)
            automation.action = .reminder(text: "Stand-up in a few minutes.")
            automation.deliveries = [.notification]
            automation.toolPolicy = .readOnly
        case .shortcut:
            automation.schedule = .manual
            automation.action = .prompt(text: "Summarise the open tasks on the project's board and what to do first.")
            automation.deliveries = [.notification]
            automation.toolPolicy = .readOnly
            automation.shortcutName = "my_shortcut"
        }
        return automation
    }
}
