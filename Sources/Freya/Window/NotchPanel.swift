import AppKit

/// Borderless, transparent panel that floats over the menu bar at the notch.
///
/// It is non-activating, so interacting with Freya never steals focus from the frontmost app,
/// yet it can still become key so text fields will work once AI modules are added.
final class NotchPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)

        // The notch is always dark, whatever the app appearance setting says.
        appearance = NSAppearance(named: .darkAqua)

        // Fully transparent window: the black notch shape is drawn by SwiftUI.
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false

        isFloatingPanel = true
        isMovable = false
        hidesOnDeactivate = false
        // The panel resizes through `setFrame`, and SwiftUI owns every animation. A system
        // window animation on top of that would fight with it.
        animationBehavior = .none

        // Above the menu bar, on every Space and over full-screen apps.
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }

    /// Required for future text input.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// AppKit normally pushes borderless windows below the menu bar. Returning the requested
    /// frame unchanged lets the panel sit flush with the top edge of the screen.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}
