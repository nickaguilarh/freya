import EventKit
import Foundation

/// Adapter: `CalendarPort` over EventKit. The `EKEventStore` is created on first use, so nothing is
/// touched (and no permission prompt appears) while the feature is off.
@MainActor
final class EventKitCalendar: CalendarPort {
    private var lazyStore: EKEventStore?

    private var store: EKEventStore {
        if let lazyStore { return lazyStore }
        let created = EKEventStore()
        lazyStore = created
        return created
    }

    func authorizationStatus() -> CalendarAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return .granted
        case .notDetermined: return .notDetermined
        default: return .denied // denied, restricted, writeOnly (cannot read)
        }
    }

    func requestAccess() async -> Bool {
        switch authorizationStatus() {
        case .granted: return true
        case .denied: return false
        case .notDetermined:
            return (try? await store.requestFullAccessToEvents()) ?? false
        }
    }

    func calendars() -> [CalendarInfo] {
        guard authorizationStatus() == .granted else { return [] }
        let defaultID = store.defaultCalendarForNewEvents?.calendarIdentifier
        return store.calendars(for: .event).map {
            CalendarInfo(id: $0.calendarIdentifier, title: $0.title, isWritable: $0.allowsContentModifications,
                         isDefault: $0.calendarIdentifier == defaultID)
        }
    }

    func events(from: Date, to: Date, calendarIDs: [String]?) async throws -> [CalendarEvent] {
        try requireAccess()
        guard to > from else { throw CalendarError.invalidRange }
        var selected: [EKCalendar]?
        if let calendarIDs {
            let all = store.calendars(for: .event)
            selected = calendarIDs.compactMap { id in all.first { $0.calendarIdentifier == id } }
            if selected?.isEmpty == true { return [] }
        }
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: selected)
        return store.events(matching: predicate)
            .sorted { $0.startDate < $1.startDate }
            .map(Self.map)
    }

    func createEvent(_ draft: CalendarEventDraft) async throws -> CalendarEvent {
        try requireAccess()
        guard draft.end > draft.start else { throw CalendarError.invalidRange }
        let calendar = try writableCalendar(id: draft.calendarID)
        let event = EKEvent(eventStore: store)
        event.calendar = calendar
        event.title = draft.title
        event.startDate = draft.start
        event.endDate = draft.end
        event.isAllDay = draft.isAllDay
        event.notes = draft.notes
        event.location = draft.location
        if let minutes = draft.alarmMinutesBefore, minutes >= 0 {
            event.addAlarm(EKAlarm(relativeOffset: -TimeInterval(minutes) * 60))
        }
        do {
            try store.save(event, span: .thisEvent, commit: true)
        } catch {
            throw CalendarError.failed("The event could not be saved: \(error.localizedDescription)")
        }
        return Self.map(event)
    }

    // MARK: - Helpers

    private func requireAccess() throws {
        guard authorizationStatus() == .granted else { throw CalendarError.accessDenied }
    }

    private func writableCalendar(id: String?) throws -> EKCalendar {
        if let id {
            guard let found = store.calendars(for: .event).first(where: { $0.calendarIdentifier == id }) else {
                throw CalendarError.calendarNotFound(id)
            }
            guard found.allowsContentModifications else { throw CalendarError.noWritableCalendar }
            return found
        }
        if let fallback = store.defaultCalendarForNewEvents, fallback.allowsContentModifications { return fallback }
        if let any = store.calendars(for: .event).first(where: \.allowsContentModifications) { return any }
        throw CalendarError.noWritableCalendar
    }

    private static func map(_ event: EKEvent) -> CalendarEvent {
        CalendarEvent(id: event.eventIdentifier ?? UUID().uuidString, title: event.title ?? "",
                      start: event.startDate, end: event.endDate, isAllDay: event.isAllDay,
                      location: event.location, notes: event.notes,
                      calendarID: event.calendar?.calendarIdentifier ?? "", calendarTitle: event.calendar?.title ?? "")
    }
}
