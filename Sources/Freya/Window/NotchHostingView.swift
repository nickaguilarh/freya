import AppKit
import SwiftUI

/// `NSHostingView` that reports pointer enter/exit and accepts the first click.
///
/// SwiftUI's `onHover` is unreliable in a non-activating panel while the app is inactive, so
/// hover is tracked here with an `.activeAlways` tracking area instead.
final class NotchHostingView<Content: View>: NSHostingView<Content> {
    /// Called with `true` when the pointer enters the view and `false` when it leaves.
    var onHoverChange: ((Bool) -> Void)?

    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }

        // `.inVisibleRect` keeps the area in sync with the view when the panel is resized.
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self,
                                  userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { onHoverChange?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChange?(false) }

    /// Lets the very first click reach the SwiftUI content even though the app is inactive.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
