import Foundation

/// Where clicking a notification takes the user. Never the settings window.
enum NotificationRoute: String, Sendable {
    /// Only brings the app forward.
    case none
    /// The Tasks section of the main window.
    case tasks
    /// The Automations section of the main window.
    case automations
    /// The notch chat, where an automation delivered its result.
    case chat
}

/// Port: user notifications (macOS banners). Adapter: `UNUserNotificationCenter`.
@MainActor
protocol NotificationPort: AnyObject {
    /// Asks for permission the first time; returns whether notifications are allowed.
    func requestAuthorization() async -> Bool
    /// Shows a notification now. The same `identifier` replaces an earlier one.
    func post(title: String, body: String, identifier: String, route: NotificationRoute) async
    func cancel(identifier: String)
    /// Called when the user clicks a notification.
    var onOpen: ((NotificationRoute) -> Void)? { get set }
}

extension NotificationPort {
    func post(title: String, body: String, identifier: String) async {
        await post(title: title, body: body, identifier: identifier, route: .none)
    }
}

/// Fake: records what would have been shown.
@MainActor
final class InMemoryNotifications: NotificationPort {
    private(set) var posted: [(title: String, body: String, identifier: String)] = []
    private(set) var routes: [String: NotificationRoute] = [:]
    var onOpen: ((NotificationRoute) -> Void)?
    var allowed = true

    init() {}

    func requestAuthorization() async -> Bool { allowed }

    func post(title: String, body: String, identifier: String, route: NotificationRoute) async {
        routes[identifier] = route
        posted.removeAll { $0.identifier == identifier }
        posted.append((title, body, identifier))
    }

    func cancel(identifier: String) { posted.removeAll { $0.identifier == identifier } }
}
