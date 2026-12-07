import CoreGraphics

/// Plain description of a display, free of AppKit types.
///
/// An adapter (`ScreenMetricsProvider`) builds this from `NSScreen`, so the core logic never
/// needs a real screen and can be tested with hand-made values.
struct ScreenMetrics: Equatable {
    /// Full frame in global screen coordinates (origin bottom-left).
    var frame: CGRect
    /// Height of the top safe-area inset; greater than 0 only on screens with a notch.
    var safeAreaTop: CGFloat
    /// Usable menu-bar areas to the left and right of the notch, if the screen has one.
    var auxiliaryTopLeftArea: CGRect?
    var auxiliaryTopRightArea: CGRect?

    /// Used only if the system reports no screens at all.
    static let placeholder = ScreenMetrics(frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                           safeAreaTop: 0,
                                           auxiliaryTopLeftArea: nil,
                                           auxiliaryTopRightArea: nil)
}
