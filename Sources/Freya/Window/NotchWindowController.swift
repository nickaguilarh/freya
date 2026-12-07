import AppKit
import SwiftUI

/// AppKit adapter: owns the panel and its hosting view, and implements `PanelPort`.
///
/// It contains no decisions. User input is forwarded through the `on…` closures and the
/// `NotchInteractor` decides what to do.
@MainActor
final class NotchWindowController: PanelPort {
    // Input callbacks, wired by the composition root (`AppDelegate`).
    var onHoverChange: ((Bool) -> Void)?
    var onClick: (() -> Void)?
    var onScreenChange: ((ScreenMetrics) -> Void)?
    var onInteractionChange: ((Interaction) -> Void)?
    var onSelectMode: ((NotchMode) -> Void)?
    var onOpenSettings: (() -> Void)?

    private let state: NotchState
    private let panel: NotchPanel
    private var screenObserver: NSObjectProtocol?

    init(state: NotchState, settings: AppSettings, chat: ChatSession, modules: [any NotchModule]) {
        self.state = state
        panel = NotchPanel(contentRect: state.targetFrame)

        let root = NotchRootView(
            state: state,
            settings: settings,
            chat: chat,
            modules: modules,
            onExpand: { [weak self] in self?.onClick?() },
            onSelectMode: { [weak self] in self?.onSelectMode?($0) },
            onOpenSettings: { [weak self] in self?.onOpenSettings?() },
            onInteractionChange: { [weak self] in self?.onInteractionChange?($0) }
        )
        let host = NotchHostingView(rootView: root)
        host.onHoverChange = { [weak self] in self?.onHoverChange?($0) }
        // The panel frame drives the size, not SwiftUI's ideal size.
        host.sizingOptions = []
        // The panel sits under the camera cutout; don't inset the content by its safe area.
        host.safeAreaRegions = []
        panel.contentView = host

        // Report when displays are connected, disconnected or change resolution.
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let metrics = ScreenMetricsProvider.current() else { return }
                self?.onScreenChange?(metrics)
            }
        }
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    func show() {
        setFrame(state.targetFrame)
        panel.orderFrontRegardless()
    }

    // MARK: - PanelPort

    /// `.none` keeps the window out of screen sharing, recordings and screenshots, while it keeps
    /// working normally on the user's own display.
    func setHiddenFromCapture(_ hidden: Bool) {
        panel.sharingType = hidden ? .none : .readOnly
    }

    var isPointerInside: Bool { panel.frame.contains(NSEvent.mouseLocation) }

    func setFrame(_ frame: CGRect) {
        // Without this, Core Animation implicitly animates the hosting layer's bounds from the
        // panel's center while the window resizes.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.setFrame(frame, display: true)
        panel.contentView?.layoutSubtreeIfNeeded()
        CATransaction.commit()
    }

    func makeKey() { panel.makeKey() }

    func resignKey() { panel.resignKey() }
}
