import CoreGraphics

/// The panel as the core sees it. Implemented by the AppKit window controller.
@MainActor
protocol PanelPort: AnyObject {
    var isPointerInside: Bool { get }
    /// Resizes/moves the panel instantly; animation belongs to the views.
    func setFrame(_ frame: CGRect)
    func makeKey()
    /// Gives the keyboard back, so a collapsed notch doesn't swallow keystrokes.
    func resignKey()
}

/// Detects "the user wants to dismiss the notch" (click outside, Escape).
@MainActor
protocol DismissalMonitorPort: AnyObject {
    func start(onDismiss: @escaping @MainActor (DismissReason) -> Void)
    func stop()
}

/// Runs delayed work. `schedule` returns a closure that cancels it.
@MainActor
protocol SchedulerPort: AnyObject {
    func schedule(after delay: Duration, _ work: @escaping @MainActor () -> Void) -> () -> Void
}
