import AppKit
import SwiftUI

/// Shows the card editor in its own floating window, so the user can drag it around (a sheet cannot move).
/// One editor at a time; each open starts from a fresh window and remembers nothing.
@MainActor
final class CardEditorWindowPresenter: NSObject, NSWindowDelegate {
    private var window: NSPanel?
    /// True until the user drags the panel: while set, every resize (SwiftUI settles the content size after the
    /// panel is shown, and keeps the top-left corner fixed) re-centers it.
    private var keepCentered = false
    private var isPositioning = false

    func show(card: BoardCard,
              isNew: Bool,
              board: BoardSession,
              onSave: @escaping (BoardCard) -> Void,
              onDelete: @escaping (UUID) -> Void) {
        close()
        let sheet = CardEditorSheet(card: card, isNew: isNew, board: board,
                                    onSave: { [weak self] in self?.close(); onSave($0) },
                                    onDelete: { [weak self] in self?.close(); onDelete($0) },
                                    onCancel: { [weak self] in self?.close() })
        let panel = NSPanel(contentViewController: NSHostingController(rootView: sheet))
        panel.styleMask = [.titled, .closable, .fullSizeContentView]
        panel.title = isNew ? "New task" : "Edit task"
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        keepCentered = true
        position(panel)
        window = panel
        RegularActivation.opened(panel)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak self, weak panel] in // content may have changed size once on screen
            guard let self, let panel, panel === self.window else { return }
            self.position(panel)
        }
    }

    func windowDidResize(_ notification: Notification) {
        guard keepCentered, let panel = notification.object as? NSPanel, panel === window else { return }
        position(panel)
    }

    /// A move we did not make is the user dragging: stop re-centering.
    func windowDidMove(_ notification: Notification) {
        if !isPositioning { keepCentered = false }
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSPanel, closing === window else { return }
        window = nil
        RegularActivation.closed(closing)
    }

    /// Centered on the screen of the window that was active (or the main screen). The size is settled first:
    /// before the hosting view lays out, the panel reports a stale size and lands off-center.
    private func position(_ panel: NSPanel) {
        isPositioning = true
        defer { isPositioning = false }
        let screen = (NSApp.keyWindow ?? NSApp.mainWindow)?.screen ?? NSScreen.main
        panel.contentViewController?.view.layoutSubtreeIfNeeded()
        guard let visible = screen?.visibleFrame else {
            panel.center()
            return
        }
        var size = panel.frame.size
        if size.height > visible.height { // a small screen: the editor scrolls inside, so it can shrink
            panel.setContentSize(NSSize(width: panel.contentLayoutRect.width, height: visible.height - 80))
            size = panel.frame.size
        }
        let origin = NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2)
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
    }
}
