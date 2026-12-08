import AppKit
import SwiftUI

/// Shows the card editor in its own floating window, so the user can drag it around (a sheet cannot move).
/// One editor at a time; each open starts from a fresh window and remembers nothing.
@MainActor
final class CardEditorWindowPresenter: NSObject, NSWindowDelegate {
    private var window: NSPanel?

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
        position(panel)
        window = panel
        RegularActivation.opened(panel)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSPanel, closing === window else { return }
        window = nil
        RegularActivation.closed(closing)
    }

    /// Centered over the window that was active, falling back to the screen center.
    private func position(_ panel: NSPanel) {
        guard let host = NSApp.keyWindow ?? NSApp.mainWindow else {
            panel.center()
            return
        }
        let size = panel.frame.size
        let frame = host.frame
        panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2))
    }
}
