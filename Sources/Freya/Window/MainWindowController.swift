import AppKit
import SwiftUI

/// Keeps Freya a regular app (Dock icon, menu bar) while any of its windows is open, and an
/// agent app again once the last one closes. Shared by the main and settings windows.
@MainActor
enum RegularActivation {
    private static var open = Set<ObjectIdentifier>()

    static func opened(_ window: NSWindow) {
        open.insert(ObjectIdentifier(window))
        NSApp.setActivationPolicy(.regular)
    }

    static func closed(_ window: NSWindow) {
        open.remove(ObjectIdentifier(window))
        if open.isEmpty { NSApp.setActivationPolicy(.accessory) }
    }
}

/// AppKit adapter: the main window (icon rail, Tasks panel, board, chat history and integrations).
/// Same approach as `SettingsWindowController`: a plain `NSWindow` hosting SwiftUI.
@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    private let makeContent: () -> AnyView
    private var window: NSWindow?

    init(makeContent: @escaping () -> AnyView) {
        self.makeContent = makeContent
    }

    func show() {
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: makeContent()))
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.title = "Freya"
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.toolbarStyle = .unified
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.setContentSize(NSSize(width: 1100, height: 720))
            window.minSize = NSSize(width: 980, height: 620)
            window.center()
            window.setFrameAutosaveName("FreyaMain") // remembers size and position
            self.window = window
        }

        if let window {
            RegularActivation.opened(window)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    func windowWillClose(_ notification: Notification) {
        if let window { RegularActivation.closed(window) }
    }
}
