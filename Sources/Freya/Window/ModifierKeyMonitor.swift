import AppKit

/// AppKit adapter: watches modifier keys system-wide (and while Freya itself is active) and reports
/// press and release of the push-to-talk key. Only modifier changes are seen, never typed text.
@MainActor
final class ModifierKeyMonitor {
    var onChange: ((Bool) -> Void)?

    private var detector = PushToTalkDetector(key: .off)
    private var global: Any?
    private var local: Any?

    var key: PushToTalkKey {
        get { detector.key }
        set {
            guard newValue != detector.key else { return }
            detector.key = newValue
            newValue == .off ? stop() : start()
        }
    }

    private func start() {
        guard global == nil else { return }
        // Watching keys system-wide needs Input Monitoring; ask once, macOS remembers the answer.
        if !CGPreflightListenEventAccess() { CGRequestListenEventAccess() }

        global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let code = event.keyCode, flags = event.modifierFlags
            Task { @MainActor in self?.handle(code, flags) }
        }
        local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handle(event.keyCode, event.modifierFlags)
            return event
        }
    }

    private func stop() {
        if let global { NSEvent.removeMonitor(global) }
        if let local { NSEvent.removeMonitor(local) }
        global = nil
        local = nil
    }

    private func handle(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags) {
        let flagIsSet = switch detector.key {
        case .rightOption: flags.contains(.option)
        case .rightCommand: flags.contains(.command)
        case .off: false
        }
        if let isDown = detector.handle(keyCode: keyCode, flagIsSet: flagIsSet) { onChange?(isDown) }
    }
}
