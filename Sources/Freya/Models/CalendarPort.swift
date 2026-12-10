import Foundation

enum CalendarAccess: Equatable, Sendable {
    case notDetermined
    case granted
    case denied
}

struct CalendarInfo: Equatable, Sendable {
    var id: String
    var title: String
    var isWritable: Bool
    var isDefault: Bool
}

struct CalendarEvent: Equatable, Sendable {
    var id: String
    var title: String
    var start: Date
    var end: Date
    var isAllDay: Bool
    var location: String?
    var notes: String?
    var calendarID: String
    var calendarTitle: String
}

struct CalendarEventDraft: Equatable, Sendable {
    var title: String
    var start: Date
    var end: Date
    var notes: String?
    var location: String?
    /// nil = the default calendar for new events.
    var calendarID: String?
    var isAllDay: Bool
    var alarmMinutesBefore: Int?

    init(title: String, start: Date, end: Date, notes: String? = nil, location: String? = nil,
         calendarID: String? = nil, isAllDay: Bool = false, alarmMinutesBefore: Int? = nil) {
        self.title = title
        self.start = start
        self.end = end
        self.notes = notes
        self.location = location
        self.calendarID = calendarID
        self.isAllDay = isAllDay
        self.alarmMinutesBefore = alarmMinutesBefore
    }

    /// "Block time for this card": an event on the card's due day (or `due` as an exact time when it
    /// has one), lasting `duration`. A due date at midnight is treated as a date, so the block starts at 9:00.
    static func forCard(title: String, notes: String?, due: Date, duration: TimeInterval = 3600,
                        calendar: Calendar = .current) -> CalendarEventDraft {
        let dayStart = calendar.startOfDay(for: due)
        let start = due == dayStart ? (calendar.date(byAdding: .hour, value: 9, to: dayStart) ?? due) : due
        let length = duration > 0 ? duration : 3600
        let trimmed = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        return CalendarEventDraft(title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                                  start: start, end: start.addingTimeInterval(length),
                                  notes: (trimmed?.isEmpty ?? true) ? nil : trimmed)
    }
}

enum CalendarError: LocalizedError, Equatable {
    case accessDenied
    case noWritableCalendar
    case calendarNotFound(String)
    case invalidRange
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .accessDenied:
            return "Freya does not have access to Calendar. Allow it in System Settings > Privacy & Security > Calendars."
        case .noWritableCalendar:
            return "There is no calendar that accepts new events."
        case .calendarNotFound(let id):
            return "No calendar with id \(id)."
        case .invalidRange:
            return "The end of the event must be after its start."
        case .failed(let message):
            return message
        }
    }
}

/// Port: the user's calendars. Adapter: EventKit (`EventKitCalendar`).
@MainActor
protocol CalendarPort: AnyObject {
    func authorizationStatus() -> CalendarAccess
    /// Asks for permission the first time; returns whether access is granted.
    func requestAccess() async -> Bool
    func calendars() -> [CalendarInfo]
    /// Events overlapping [from, to], sorted by start. `calendarIDs` nil = every calendar.
    func events(from: Date, to: Date, calendarIDs: [String]?) async throws -> [CalendarEvent]
    func createEvent(_ draft: CalendarEventDraft) async throws -> CalendarEvent
}

/// Fake: granted by default, keeps events in memory.
@MainActor
final class InMemoryCalendar: CalendarPort {
    var access: CalendarAccess
    var requestResult = true
    var stored: [CalendarEvent]
    var available: [CalendarInfo]

    init(access: CalendarAccess = .granted, events: [CalendarEvent] = [], calendars: [CalendarInfo]? = nil) {
        self.access = access
        self.stored = events
        self.available = calendars ?? [
            CalendarInfo(id: "work", title: "Work", isWritable: true, isDefault: true),
            CalendarInfo(id: "holidays", title: "Holidays", isWritable: false, isDefault: false)
        ]
    }

    func authorizationStatus() -> CalendarAccess { access }

    func requestAccess() async -> Bool {
        if access == .notDetermined { access = requestResult ? .granted : .denied }
        return access == .granted
    }

    func calendars() -> [CalendarInfo] { access == .granted ? available : [] }

    func events(from: Date, to: Date, calendarIDs: [String]?) async throws -> [CalendarEvent] {
        guard access == .granted else { throw CalendarError.accessDenied }
        return stored
            .filter { $0.start < to && $0.end > from && (calendarIDs?.contains($0.calendarID) ?? true) }
            .sorted { $0.start < $1.start }
    }

    func createEvent(_ draft: CalendarEventDraft) async throws -> CalendarEvent {
        guard access == .granted else { throw CalendarError.accessDenied }
        guard draft.end > draft.start else { throw CalendarError.invalidRange }
        let target: CalendarInfo
        if let id = draft.calendarID {
            guard let found = available.first(where: { $0.id == id }) else { throw CalendarError.calendarNotFound(id) }
            guard found.isWritable else { throw CalendarError.noWritableCalendar }
            target = found
        } else {
            guard let found = available.first(where: { $0.isDefault && $0.isWritable })
                    ?? available.first(where: \.isWritable) else { throw CalendarError.noWritableCalendar }
            target = found
        }
        let event = CalendarEvent(id: UUID().uuidString, title: draft.title, start: draft.start, end: draft.end,
                                  isAllDay: draft.isAllDay, location: draft.location, notes: draft.notes,
                                  calendarID: target.id, calendarTitle: target.title)
        stored.append(event)
        return event
    }
}
