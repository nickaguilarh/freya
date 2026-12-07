import AppKit

/// Adapter: reads the real displays and turns them into the core's `ScreenMetrics`.
@MainActor
enum ScreenMetricsProvider {
    /// Screen that hosts the panel: the notched built-in display if present, else the main one.
    static func current() -> ScreenMetrics? {
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 })
                ?? NSScreen.main
                ?? NSScreen.screens.first else { return nil }

        return ScreenMetrics(frame: screen.frame,
                             safeAreaTop: screen.safeAreaInsets.top,
                             auxiliaryTopLeftArea: screen.auxiliaryTopLeftArea,
                             auxiliaryTopRightArea: screen.auxiliaryTopRightArea)
    }
}
