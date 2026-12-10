import AppKit
import UserNotifications

/// `NotificationPort` over `UNUserNotificationCenter`. Does nothing when the process has no bundle identifier
/// (for example a bare debug binary), because the center would raise an exception there.
@MainActor
final class UserNotificationCenterAdapter: NSObject, NotificationPort, UNUserNotificationCenterDelegate {
    private let center: UNUserNotificationCenter?
    var onOpen: ((NotificationRoute) -> Void)?

    override init() {
        center = Bundle.main.bundleIdentifier != nil ? UNUserNotificationCenter.current() : nil
        super.init()
        center?.delegate = self
    }

    func requestAuthorization() async -> Bool {
        guard let center else { return false }
        return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func post(title: String, body: String, identifier: String, route: NotificationRoute) async {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["route": route.rawValue]
        // Same identifier replaces the earlier request and its delivered banner.
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
        try? await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
    }

    func cancel(identifier: String) {
        center?.removePendingNotificationRequests(withIdentifiers: [identifier])
        center?.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    // MARK: - UNUserNotificationCenterDelegate

    /// Show the banner even while Freya is the active app.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    /// Clicking a notification opens the place it came from (see `NotificationRoute`).
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let raw = response.notification.request.content.userInfo["route"] as? String
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                NSApp.activate(ignoringOtherApps: true)
                self.onOpen?(raw.flatMap(NotificationRoute.init(rawValue:)) ?? .none)
            }
        }
        completionHandler()
    }
}
