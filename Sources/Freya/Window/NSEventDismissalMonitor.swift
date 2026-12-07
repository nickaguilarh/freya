import AppKit

/// Adapter: `DismissalMonitorPort` backed by `NSEvent` monitors.
@MainActor
final class NSEventDismissalMonitor: DismissalMonitorPort {
    private static let escapeKeyCode: UInt16 = 53

    private var globalMonitor: Any?
    private var localMonitor: Any?

    func start(onDismiss: @escaping @MainActor (DismissReason) -> Void) {
        stop()

        // Global monitors only see events sent to *other* apps, which is exactly
        // "a click outside the panel".
        globalMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { _ in
            MainActor.assumeIsolated { onDismiss(.outsideClick) }
        }

        // Escape while the panel is key. Returning nil swallows the key press.
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            guard event.keyCode == Self.escapeKeyCode else { return event }
            MainActor.assumeIsolated { onDismiss(.escape) }
            return nil
        }
    }

    func stop() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
    }
}
