import CoreGraphics

/// Physical notch metrics for one screen, in global screen coordinates (origin bottom-left).
struct NotchGeometry: Equatable {
    /// Size used on displays without a notch (external monitors, older Macs).
    static let fallbackSize = CGSize(width: 200, height: 34)

    /// Extra black "ears" on each side of the notch while collapsed. They make the collapsed
    /// shape (and its status dot) visible next to the camera housing.
    static let collapsedEarWidth: CGFloat = 24

    let screenFrame: CGRect
    /// Real notch size, or `fallbackSize` when the screen has none.
    let notchSize: CGSize
    /// Horizontal center of the notch in screen coordinates.
    let notchMidX: CGFloat
    let hasNotch: Bool

    /// Height that content must clear to stay out of the camera cutout.
    var safeAreaTop: CGFloat { notchSize.height }

    /// Panel size while collapsed: the notch plus an ear on each side.
    var collapsedSize: CGSize {
        CGSize(width: notchSize.width + Self.collapsedEarWidth * 2, height: notchSize.height)
    }

    init(metrics: ScreenMetrics) {
        screenFrame = metrics.frame

        if metrics.safeAreaTop > 0,
           let left = metrics.auxiliaryTopLeftArea,
           let right = metrics.auxiliaryTopRightArea {
            // The notch is the gap between the usable menu-bar areas on its left and right.
            let width = max(right.minX - left.maxX, 0)
            notchSize = CGSize(width: width, height: metrics.safeAreaTop)
            notchMidX = left.maxX + width / 2
            hasNotch = true
        } else {
            notchSize = Self.fallbackSize
            notchMidX = metrics.frame.midX
            hasNotch = false
        }
    }

    /// Frame of a panel of `size`, centered on the notch and flush with the top of the screen.
    func frame(for size: CGSize) -> CGRect {
        CGRect(x: notchMidX - size.width / 2,
               y: screenFrame.maxY - size.height,
               width: size.width,
               height: size.height)
    }
}
