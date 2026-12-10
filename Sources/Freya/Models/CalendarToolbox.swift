// swiftlint:disable line_length
import Foundation

/// The calendar tools of the AI and of the MCP server. Reads and creates events through `CalendarPort`;
/// nothing is edited or deleted. When the feature is off or access is missing, every call returns a
/// failure that says how to switch it on.
@MainActor
final class CalendarToolbox: AIToolProvider {
    static let prefix = "calendar_"
    static let eventLimit = 100
    static let maxRangeDays = 62
    static let defaultDurationMinutes = 60
    let id = "calendar"
    let title = "Calendar"

    let tools: [AIToolSpec]
    private let calendarPort: any CalendarPort
    private let isEnabled: () -> Bool
    private let now: () -> Date
    private let calendar: Calendar

    init(calendar port: any CalendarPort, isEnabled: @escaping () -> Bool, now: @escaping () -> Date = Date.init,
         calendar: Calendar = .current) {
        self.calendarPort = port
        self.isEnabled = isEnabled
        self.now = now
        self.calendar = calendar
        self.tools = Self.specs()
    }

    func call(name: String, argumentsJSON: String) async -> AIToolResult {
        guard name.hasPrefix(Self.prefix), tools.contains(where: { $0.name == name }) else {
            let names = tools.map(\.name).joined(separator: ", ")
            return .failure("Unknown tool '\(name)'. Available tools: \(names).")
        }
        guard isEnabled() else {
            return .failure("The Calendar integration is off. Ask the user to turn it on in Settings > Integrations > Calendar.")
        }
        switch calendarPort.authorizationStatus() {
        case .granted: break
        case .notDetermined:
            return .failure("Freya has not been given access to Calendar yet. Ask the user to press 'Grant access' in Settings > Integrations > Calendar.")
        case .denied:
            return .failure("Calendar access is denied. Ask the user to allow Freya in System Settings > Privacy & Security > Calendars.")
        }
        do {
            let args = try CalendarArgs(json: argumentsJSON)
            let result: [String: Any]
            switch String(name.dropFirst(Self.prefix.count)) {
            case "list_calendars": result = listCalendars()
            case "list_events": result = try await listEvents(args)
            case "create_event": result = try await createEvent(args)
            default: throw CalendarToolError("Unknown tool '\(name)'.")
            }
            return .ok(try Self.encode(result))
        } catch let error as CalendarToolError {
            return .failure(error.message)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    // MARK: - Tools

    private func listCalendars() -> [String: Any] {
        ["calendars": calendarPort.calendars().map { info -> [String: Any] in
            ["id": info.id, "title": info.title, "writable": info.isWritable, "default": info.isDefault]
        }]
    }

    private func listEvents(_ args: CalendarArgs) async throws -> [String: Any] {
        let range = try resolveRange(from: try args.optionalString("from"), to: try args.optionalString("to"))
        let ids = try args.optionalStringArray("calendar_ids")
        let found = try await calendarPort.events(from: range.start, to: range.end, calendarIDs: ids)
        var result: [String: Any] = [
            "from": stamp(range.start), "to": stamp(range.end), "total": found.count,
            "events": found.prefix(Self.eventLimit).map(eventJSON)
        ]
        if found.count > Self.eventLimit { result["note"] = "Showing the first \(Self.eventLimit) events. Ask for a shorter range." }
        return result
    }

    private func createEvent(_ args: CalendarArgs) async throws -> [String: Any] {
        let title = try args.string("title").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw CalendarToolError("'title' must not be empty.") }
        let startText = try args.string("start")
        guard let start = parseInstant(startText) else {
            throw CalendarToolError("'start' is not an ISO-8601 date or date-time. Use 2026-12-31T15:00:00-06:00 or 2026-12-31.")
        }
        let allDay = (try args.optionalBool("all_day")) ?? start.dateOnly
        let end = try resolveEnd(args, start: start.date, allDay: allDay)
        guard end > start.date else { throw CalendarToolError("The event must end after it starts.") }
        let alarm = try args.optionalInt("alarm")
        if let alarm, alarm < 0 { throw CalendarToolError("'alarm' is minutes before the start and must be 0 or greater.") }
        let calendarID = try args.optionalString("calendar_id")
        if let calendarID, !calendarPort.calendars().contains(where: { $0.id == calendarID }) {
            throw CalendarToolError("No calendar with id \(calendarID). Call calendar_list_calendars to see the valid ids.")
        }
        let draft = CalendarEventDraft(title: title, start: start.date, end: end,
                                       notes: try args.optionalString("notes"), location: try args.optionalString("location"),
                                       calendarID: calendarID, isAllDay: allDay, alarmMinutesBefore: alarm)
        let created = try await calendarPort.createEvent(draft)
        return ["created": eventJSON(created)]
    }

    private func resolveEnd(_ args: CalendarArgs, start: Date, allDay: Bool) throws -> Date {
        if let endText = try args.optionalString("end") {
            guard let end = parseInstant(endText) else {
                throw CalendarToolError("'end' is not an ISO-8601 date or date-time.")
            }
            // A date-only end of an all-day event is inclusive.
            guard allDay, end.dateOnly else { return end.date }
            return calendar.date(byAdding: .day, value: 1, to: end.date) ?? end.date
        }
        if let minutes = try args.optionalInt("duration_minutes") {
            guard minutes > 0, minutes <= 60 * 24 * 14 else { throw CalendarToolError("'duration_minutes' must be between 1 and 20160.") }
            return start.addingTimeInterval(TimeInterval(minutes) * 60)
        }
        if allDay { return calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: start)) ?? start }
        return start.addingTimeInterval(TimeInterval(Self.defaultDurationMinutes) * 60)
    }

    // MARK: - Dates

    private struct Instant {
        let date: Date
        let dateOnly: Bool
    }

    /// `from`/`to` of a range. Keywords: today, tomorrow, this_week, next_7_days.
    private func resolveRange(from: String?, to: String?) throws -> (start: Date, end: Date) {
        let current = now()
        let today = calendar.startOfDay(for: current)
        func days(_ count: Int, from base: Date) -> Date { calendar.date(byAdding: .day, value: count, to: base) ?? base }
        let keyword = (from ?? "today").trimmingCharacters(in: .whitespaces).lowercased()
        var range: (Date, Date)
        switch keyword {
        case "today": range = (today, days(1, from: today))
        case "tomorrow": range = (days(1, from: today), days(2, from: today))
        case "this_week":
            let week = calendar.dateInterval(of: .weekOfYear, for: current)
            range = (week?.start ?? today, week?.end ?? days(7, from: today))
        case "next_7_days": range = (today, days(7, from: today))
        default:
            guard let start = parseInstant(from ?? "") else {
                throw CalendarToolError("'from' must be today, tomorrow, this_week, next_7_days or an ISO-8601 date or date-time.")
            }
            range = (start.date, start.dateOnly ? days(1, from: start.date) : start.date.addingTimeInterval(86_400))
        }
        if let to {
            let text = to.trimmingCharacters(in: .whitespaces)
            guard let end = parseInstant(text) else { throw CalendarToolError("'to' must be an ISO-8601 date or date-time.") }
            // A date-only `to` includes that whole day.
            range.1 = end.dateOnly ? days(1, from: end.date) : end.date
        }
        guard range.1 > range.0 else { throw CalendarToolError("'to' must be after 'from'.") }
        guard range.1.timeIntervalSince(range.0) <= Double(Self.maxRangeDays) * 86_400 else {
            throw CalendarToolError("The range is longer than \(Self.maxRangeDays) days. Ask for a shorter one.")
        }
        return range
    }

    private func parseInstant(_ raw: String) -> Instant? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let full = ISO8601DateFormatter()
        full.formatOptions = [.withInternetDateTime]
        if let date = full.date(from: text) { return Instant(date: date, dateOnly: false) }
        full.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = full.date(from: text) { return Instant(date: date, dateOnly: false) }
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.calendar = calendar
        local.timeZone = calendar.timeZone
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm"] {
            local.dateFormat = format
            if let date = local.date(from: text) { return Instant(date: date, dateOnly: false) }
        }
        local.dateFormat = "yyyy-MM-dd"
        if let date = local.date(from: text) { return Instant(date: date, dateOnly: true) }
        return nil
    }

    private func stamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = calendar.timeZone
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private func eventJSON(_ event: CalendarEvent) -> [String: Any] {
        var entry: [String: Any] = [
            "id": event.id, "title": event.title, "start": stamp(event.start), "end": stamp(event.end),
            "all_day": event.isAllDay, "calendar_id": event.calendarID, "calendar": event.calendarTitle
        ]
        if let location = event.location, !location.isEmpty { entry["location"] = location }
        if let notes = event.notes, !notes.isEmpty { entry["notes"] = notes }
        return entry
    }

    private static func encode(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Arguments

private struct CalendarToolError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

private struct CalendarArgs {
    private let values: [String: Any]

    init(json: String) throws {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { values = [:]; return }
        guard let data = trimmed.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw CalendarToolError("The arguments are not valid JSON. Send a single JSON object, for example {\"title\": \"...\"}.")
        }
        values = object
    }

    private func raw(_ key: String) -> Any? {
        guard let value = values[key], !(value is NSNull) else { return nil }
        return value
    }

    func string(_ key: String) throws -> String {
        guard let value = raw(key) else { throw CalendarToolError("Missing required argument '\(key)'.") }
        guard let text = value as? String else { throw CalendarToolError("'\(key)' must be a string.") }
        return text
    }

    func optionalString(_ key: String) throws -> String? {
        guard let value = raw(key) else { return nil }
        guard let text = value as? String else { throw CalendarToolError("'\(key)' must be a string.") }
        return text
    }

    func optionalStringArray(_ key: String) throws -> [String]? {
        guard let value = raw(key) else { return nil }
        guard let items = value as? [Any], items.allSatisfy({ $0 is String }) else {
            throw CalendarToolError("'\(key)' must be an array of strings.")
        }
        return items.compactMap { $0 as? String }
    }

    func optionalInt(_ key: String) throws -> Int? {
        guard let value = raw(key) else { return nil }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue == number.doubleValue.rounded(), abs(number.doubleValue) < 1e9 else {
            throw CalendarToolError("'\(key)' must be an integer.")
        }
        return number.intValue
    }

    func optionalBool(_ key: String) throws -> Bool? {
        guard let value = raw(key) else { return nil }
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
            throw CalendarToolError("'\(key)' must be true or false.")
        }
        return number.boolValue
    }
}

// MARK: - Specs

private extension CalendarToolbox {
    static func specs() -> [AIToolSpec] {
        [
            spec("list_calendars", "List the calendars with their ids, and which ones accept new events (writable) and which is the default.",
                 [:], [], readOnly: true),
            spec("list_events",
                 "List events in a range, sorted by start (max \(eventLimit)). Max range \(maxRangeDays) days. Without arguments it lists today.",
                 ["from": prop("string", "today, tomorrow, this_week, next_7_days, or an ISO-8601 date or date-time. Default today."),
                  "to": prop("string", "End of the range, ISO-8601. A plain date includes that whole day. Defaults to the end of the 'from' period."),
                  "calendar_ids": ["type": "array", "items": ["type": "string"], "description": "Only these calendars (ids from calendar_list_calendars)."]],
                 [], readOnly: true),
            spec("create_event",
                 "Create a calendar event. Give end or duration_minutes (default \(defaultDurationMinutes)). A plain date as start makes an all-day event. Existing events are never changed.",
                 ["title": prop("string", "Event title."),
                  "start": prop("string", "ISO-8601 date-time (2026-12-31T15:00:00-06:00, or local without offset) or date for all-day."),
                  "end": prop("string", "ISO-8601 end. Optional if duration_minutes is given."),
                  "duration_minutes": ["type": "integer", "minimum": 1, "description": "Length in minutes."],
                  "all_day": ["type": "boolean", "description": "All-day event. Implied when start is a plain date."],
                  "notes": prop("string", "Free-text notes."),
                  "location": prop("string", "Location."),
                  "calendar_id": prop("string", "Calendar id from calendar_list_calendars. Defaults to the default calendar."),
                  "alarm": ["type": "integer", "minimum": 0, "description": "Alert N minutes before the start."]],
                 ["title", "start"])
        ]
    }

    static func prop(_ type: String, _ description: String) -> [String: Any] {
        ["type": type, "description": description]
    }

    static func spec(_ name: String, _ description: String, _ properties: [String: [String: Any]],
                     _ required: [String], readOnly: Bool = false) -> AIToolSpec {
        let schema: [String: Any] = [
            "type": "object", "properties": properties, "required": required, "additionalProperties": false
        ]
        let data = (try? JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys])) ?? Data("{}".utf8)
        return AIToolSpec(name: prefix + name, description: description,
                          inputSchemaJSON: String(decoding: data, as: UTF8.self), readOnly: readOnly)
    }
}

// swiftlint:enable line_length
