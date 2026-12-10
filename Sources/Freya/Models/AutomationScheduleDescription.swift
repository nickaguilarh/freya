import Foundation

/// Plain-words descriptions and validation for automations. Pure, so the editor and the list share them.
enum AutomationScheduleDescription {
    /// Calendar weekday numbers in display order (Monday first).
    static let weekdayOrder = [2, 3, 4, 5, 6, 7, 1]
    private static let shortNames = [1: "Sun", 2: "Mon", 3: "Tue", 4: "Wed", 5: "Thu", 6: "Fri", 7: "Sat"]

    static func shortName(ofWeekday weekday: Int) -> String { shortNames[weekday] ?? "?" }

    static func time(hour: Int, minute: Int) -> String { String(format: "%02d:%02d", hour, minute) }

    static func describe(_ schedule: AutomationSchedule,
                         calendar: Calendar = .current,
                         locale: Locale = .current) -> String {
        switch schedule {
        case .manual:
            return "Manual"
        case .once(let date):
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.locale = locale
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            return "Once on \(formatter.string(from: date))"
        case .daily(let hour, let minute, let weekdays):
            let clock = time(hour: hour, minute: minute)
            let days = Set(weekdays.filter { (1...7).contains($0) })
            if days.isEmpty || days.count == 7 { return "Every day at \(clock)" }
            if days == [2, 3, 4, 5, 6] { return "Weekdays at \(clock)" }
            if days == [1, 7] { return "Weekends at \(clock)" }
            let names = weekdayOrder.filter { days.contains($0) }.map(shortName(ofWeekday:))
            return "Every \(names.joined(separator: ", ")) at \(clock)"
        }
    }

    /// Why an automation can't be saved yet; empty when it is valid.
    static func issues(of automation: Automation) -> [String] {
        var found: [String] = []
        if automation.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { found.append("Add a title.") }
        found += actionIssues(automation.action)
        if case .daily(let hour, let minute, _) = automation.schedule,
           !(0...23).contains(hour) || !(0...59).contains(minute) {
            found.append("The time is not valid.")
        }
        if let name = automation.shortcutName, !name.isEmpty, sanitizedShortcutName(name) != name {
            found.append("Shortcut name: use lowercase letters, digits and underscores.")
        }
        return found
    }

    private static func actionIssues(_ action: AutomationAction) -> [String] {
        switch action {
        case .reminder(let text):
            return text.trimmed.isEmpty ? ["Write the reminder text."] : []
        case .prompt(let text):
            return text.trimmed.isEmpty ? ["Write the prompt."] : []
        case .tool(let name, let json):
            var found: [String] = []
            if name.trimmed.isEmpty { found.append("Enter the tool name.") }
            if !isValidJSONObject(json) { found.append("The arguments must be a JSON object, like {}.") }
            return found
        }
    }

    static func isValid(_ automation: Automation) -> Bool { issues(of: automation).isEmpty }

    /// `"Daily Plan!"` becomes `daily_plan`. Empty when nothing usable remains.
    static func sanitizedShortcutName(_ raw: String) -> String {
        var result = ""
        var lastWasSeparator = true
        for scalar in raw.lowercased().unicodeScalars {
            if (scalar.value >= 97 && scalar.value <= 122) || (scalar.value >= 48 && scalar.value <= 57) {
                result.unicodeScalars.append(scalar)
                lastWasSeparator = false
            } else if !lastWasSeparator {
                result.append("_")
                lastWasSeparator = true
            }
        }
        while result.hasSuffix("_") { result.removeLast() }
        return result
    }

    static func isValidJSONObject(_ json: String) -> Bool {
        let text = json.trimmed
        if text.isEmpty { return true }
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else { return false }
        return object is [String: Any]
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
