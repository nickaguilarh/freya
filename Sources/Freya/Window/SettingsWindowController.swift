import AppKit
import SwiftUI

/// AppKit adapter: the settings window.
///
/// Freya is an agent app (no Dock icon, no menu bar), so the SwiftUI `Settings` scene is
/// unreliable here. This owns a plain `NSWindow` instead. While it is open the app becomes a
/// regular one, which brings the window forward and gives it a menu bar (so ⌘V and ⌘Q work).
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    /// Builds the content, handing it the callback to report which pane is showing.
    private let makeContent: (_ onPaneChange: @escaping (SettingsPane) -> Void) -> AnyView
    private var window: NSWindow?
    private var title = SettingsPane.ai.title

    init(makeContent: @escaping (_ onPaneChange: @escaping (SettingsPane) -> Void) -> AnyView) {
        self.makeContent = makeContent
    }

    /// The title bar shows the selected pane, as in System Settings. (`navigationTitle` doesn't
    /// reach a window created from AppKit.)
    private func paneChanged(_ pane: SettingsPane) {
        title = pane.title
        window?.title = title
    }

    func show() {
        if window == nil {
            let window = EscapableWindow(contentViewController: NSHostingController(rootView: makeContent { [weak self] in self?.paneChanged($0) }))
            // Sidebar window like System Settings: content runs under a transparent title bar.
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.title = title
            window.titlebarAppearsTransparent = true
            window.toolbarStyle = .unified
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.setContentSize(NSSize(width: 760, height: 540))
            window.minSize = NSSize(width: 700, height: 460)
            window.center()
            window.setFrameAutosaveName("FreyaSettings") // remembers size and position
            self.window = window
        }

        if let window { RegularActivation.opened(window) }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        // Don't start with the first text field focused and its text selected.
        window?.makeFirstResponder(nil)
    }

    func windowWillClose(_ notification: Notification) {
        // Back to an agent app (no Dock icon) once no window is left.
        if let window { RegularActivation.closed(window) }
    }
}

/// A window that closes on Escape, as the macOS settings do. Escape reaches it only when nothing in front
/// (a sheet, a popover, an open menu or a text field being edited) used it first.
private final class EscapableWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        performClose(sender)
    }
}
