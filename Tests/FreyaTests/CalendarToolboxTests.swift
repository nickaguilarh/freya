import XCTest

@MainActor
final class CalendarToolboxTests: XCTestCase {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        return calendar
    }

    private func date(_ text: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)!
    }

    // Wednesday 2026-12-09 10:00 UTC.
    private func make(access: CalendarAccess = .granted, enabled: Bool = true,
                      events: [CalendarEvent] = []) -> (CalendarToolbox, InMemoryCalendar) {
        let port = InMemoryCalendar(access: access, events: events)
        let toolbox = CalendarToolbox(calendar: port, isEnabled: { enabled },
                                      now: { self.date("2026-12-09T10:00:00Z") }, calendar: utc)
        return (toolbox, port)
    }

    private func event(_ title: String, _ start: String, _ end: String, calendar: String = "work") -> CalendarEvent {
        CalendarEvent(id: title, title: title, start: date(start), end: date(end), isAllDay: false,
                      location: nil, notes: nil, calendarID: calendar, calendarTitle: calendar)
    }

    private func json(_ result: AIToolResult) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any])
    }

    func testIdentityAndSpecs() throws {
        let (toolbox, _) = make()
        XCTAssertEqual(toolbox.id, "calendar")
        XCTAssertEqual(toolbox.title, "Calendar")
        XCTAssertEqual(toolbox.tools.map(\.name), ["calendar_list_calendars", "calendar_list_events", "calendar_create_event"])
        XCTAssertEqual(Set(toolbox.tools.filter(\.readOnly).map(\.name)), ["calendar_list_calendars", "calendar_list_events"])
        for tool in toolbox.tools {
            XCTAssertNotNil(try? JSONSerialization.jsonObject(with: Data(tool.inputSchemaJSON.utf8)), tool.name)
        }
    }

    func testListCalendars() async throws {
        let (toolbox, _) = make()
        let result = await toolbox.call(name: "calendar_list_calendars", argumentsJSON: "{}")
        XCTAssertFalse(result.isError)
        let calendars = try XCTUnwrap(json(result)["calendars"] as? [[String: Any]])
        XCTAssertEqual(calendars.count, 2)
        XCTAssertEqual(calendars.first?["default"] as? Bool, true)
    }

    func testListEventsDefaultsToToday() async throws {
        let (toolbox, _) = make(events: [
            event("Standup", "2026-12-09T15:00:00Z", "2026-12-09T15:30:00Z"),
            event("Tomorrow", "2026-12-10T15:00:00Z", "2026-12-10T16:00:00Z")
        ])
        let result = await toolbox.call(name: "calendar_list_events", argumentsJSON: "")
        let events = try XCTUnwrap(json(result)["events"] as? [[String: Any]])
        XCTAssertEqual(events.map { $0["title"] as? String }, ["Standup"])
    }

    func testRangeKeywords() async throws {
        let (toolbox, _) = make(events: [
            event("Mon", "2026-12-07T09:00:00Z", "2026-12-07T10:00:00Z"),
            event("Wed", "2026-12-09T09:00:00Z", "2026-12-09T10:00:00Z"),
            event("Thu", "2026-12-10T09:00:00Z", "2026-12-10T10:00:00Z"),
            event("Next week", "2026-12-14T09:00:00Z", "2026-12-14T10:00:00Z"),
            event("Later", "2026-12-17T09:00:00Z", "2026-12-17T10:00:00Z")
        ])
        func titles(_ args: String) async throws -> [String?] {
            let result = await toolbox.call(name: "calendar_list_events", argumentsJSON: args)
            XCTAssertFalse(result.isError, result.text)
            return try XCTUnwrap(json(result)["events"] as? [[String: Any]]).map { $0["title"] as? String }
        }
        let tomorrow = try await titles(#"{"from":"tomorrow"}"#)
        XCTAssertEqual(tomorrow, ["Thu"])
        let week = try await titles(#"{"from":"this_week"}"#)
        XCTAssertEqual(week, ["Mon", "Wed", "Thu"])
        let next7 = try await titles(#"{"from":"next_7_days"}"#)
        XCTAssertEqual(next7, ["Wed", "Thu", "Next week"])
        let explicit = try await titles(#"{"from":"2026-12-10","to":"2026-12-14"}"#)
        XCTAssertEqual(explicit, ["Thu", "Next week"])
        let filtered = try await titles(#"{"from":"next_7_days","calendar_ids":["other"]}"#)
        XCTAssertEqual(filtered, [])
    }

    func testBadRangeArguments() async {
        let (toolbox, _) = make()
        for args in [#"{"from":"someday"}"#, #"{"from":"2026-12-10","to":"2026-12-01"}"#,
                     #"{"from":"2026-01-01","to":"2026-12-01"}"#, #"{"to":5}"#, "[1]", "{bad"] {
            let result = await toolbox.call(name: "calendar_list_events", argumentsJSON: args)
            XCTAssertTrue(result.isError, args)
        }
    }

    func testCreateEventWithDuration() async throws {
        let (toolbox, port) = make()
        let args = #"{"title":" Focus ","start":"2026-12-09T14:00:00Z","duration_minutes":90,"notes":"deep work","alarm":10}"#
        let result = await toolbox.call(name: "calendar_create_event", argumentsJSON: args)
        XCTAssertFalse(result.isError, result.text)
        let stored = try XCTUnwrap(port.stored.first)
        XCTAssertEqual(stored.title, "Focus")
        XCTAssertEqual(stored.end.timeIntervalSince(stored.start), 5400)
        XCTAssertEqual(stored.calendarID, "work")
        XCTAssertEqual(stored.notes, "deep work")
        XCTAssertNotNil(try json(result)["created"])
    }

    func testCreateEventDefaultsAndAllDay() async throws {
        let (toolbox, port) = make()
        _ = await toolbox.call(name: "calendar_create_event", argumentsJSON: #"{"title":"A","start":"2026-12-09T14:00:00Z"}"#)
        XCTAssertEqual(port.stored.last.map { $0.end.timeIntervalSince($0.start) }, 3600)
        _ = await toolbox.call(name: "calendar_create_event", argumentsJSON: #"{"title":"B","start":"2026-12-24","end":"2026-12-25"}"#)
        let allDay = try XCTUnwrap(port.stored.last)
        XCTAssertTrue(allDay.isAllDay)
        XCTAssertEqual(allDay.end.timeIntervalSince(allDay.start), 2 * 86_400)
    }

    func testCreateEventRejectsBadArguments() async {
        let (toolbox, port) = make()
        let bad = [
            "{}", #"{"title":"x"}"#, #"{"title":"  ","start":"2026-12-09T14:00:00Z"}"#,
            #"{"title":"x","start":"tomorrow-ish"}"#,
            #"{"title":"x","start":"2026-12-09T14:00:00Z","end":"2026-12-09T13:00:00Z"}"#,
            #"{"title":"x","start":"2026-12-09T14:00:00Z","duration_minutes":0}"#,
            #"{"title":"x","start":"2026-12-09T14:00:00Z","alarm":-1}"#,
            #"{"title":"x","start":"2026-12-09T14:00:00Z","calendar_id":"nope"}"#,
            #"{"title":"x","start":"2026-12-09T14:00:00Z","calendar_id":"holidays"}"#
        ]
        for args in bad {
            let result = await toolbox.call(name: "calendar_create_event", argumentsJSON: args)
            XCTAssertTrue(result.isError, args)
        }
        XCTAssertTrue(port.stored.isEmpty)
    }

    func testDisabledAndDeniedReturnFailures() async {
        let (off, _) = make(enabled: false)
        let disabled = await off.call(name: "calendar_list_calendars", argumentsJSON: "{}")
        XCTAssertTrue(disabled.isError)
        XCTAssertTrue(disabled.text.contains("Settings"))

        let (denied, port) = make(access: .denied)
        let blocked = await denied.call(name: "calendar_create_event", argumentsJSON: #"{"title":"x","start":"2026-12-09T14:00:00Z"}"#)
        XCTAssertTrue(blocked.isError)
        XCTAssertTrue(blocked.text.contains("Privacy"))
        XCTAssertTrue(port.stored.isEmpty)

        let (undecided, _) = make(access: .notDetermined)
        let pending = await undecided.call(name: "calendar_list_events", argumentsJSON: "{}")
        XCTAssertTrue(pending.isError)
        XCTAssertTrue(pending.text.contains("Grant access"))
    }

    func testUnknownTool() async {
        let (toolbox, _) = make()
        let result = await toolbox.call(name: "calendar_delete_event", argumentsJSON: "{}")
        XCTAssertTrue(result.isError)
    }

    // MARK: - forCard

    func testForCardWithDateOnlyDueStartsAtNine() {
        let draft = CalendarEventDraft.forCard(title: " Ship it ", notes: "  ", due: date("2026-12-20T00:00:00Z"),
                                               duration: 5400, calendar: utc)
        XCTAssertEqual(draft.title, "Ship it")
        XCTAssertNil(draft.notes)
        XCTAssertEqual(draft.start, date("2026-12-20T09:00:00Z"))
        XCTAssertEqual(draft.end, date("2026-12-20T10:30:00Z"))
        XCTAssertFalse(draft.isAllDay)
    }

    func testForCardKeepsExactTimeAndFixesBadDuration() {
        let draft = CalendarEventDraft.forCard(title: "Call", notes: "agenda", due: date("2026-12-20T15:30:00Z"),
                                               duration: 0, calendar: utc)
        XCTAssertEqual(draft.start, date("2026-12-20T15:30:00Z"))
        XCTAssertEqual(draft.end, date("2026-12-20T16:30:00Z"))
        XCTAssertEqual(draft.notes, "agenda")
    }
}
