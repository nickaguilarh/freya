import Foundation

/// Everything that tunes how the notch behaves: timings and feature flags. Injectable, so tests
/// don't have to wait, and changeable at runtime from the settings.
struct NotchBehavior: Equatable {
    /// Pointer must rest on the collapsed notch this long before it expands (avoids accidental triggers).
    var hoverDebounce: Duration = .milliseconds(150)
    /// Time the pointer may stay off the expanded panel before it collapses by itself.
    var autoCollapseDelay: Duration = .seconds(1)
    /// Duration of the expand/collapse animation.
    var animationDuration: TimeInterval = 0.25

    /// Feature flag: hovering the collapsed notch expands it (a click always does).
    var hoverToExpand = true
    /// Feature flag: the expanded notch collapses itself when the pointer leaves.
    var autoCollapse = true

    /// The panel shrinks just after the collapse animation ends.
    var panelShrinkDelay: Duration { .seconds(animationDuration + 0.02) }

    static let standard = NotchBehavior()
}
