import SwiftUI

/// Collapsed content: a status dot centered in the right "ear", beside the camera housing.
/// Inactive: the colour picked in Settings > Personalization (white by default). Green: working (pulses).
/// Orange: needs attention (an error or an unread reply).
struct CollapsedNotchView: View {
    let state: DotState

    @Environment(AppSettings.self) private var settings

    private enum Style {
        static let dotSize: CGFloat = 6
    }

    private var features: FeatureFlags { settings.preferences.features }

    private var dotColor: NSColor {
        switch state {
        case .inactive: NSColor(settings.preferences.personalization.dotColor.color)
        case .working: .systemGreen
        case .attention: .systemOrange
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            if features.showStatusDot {
                StatusDot(color: dotColor,
                          pulsing: state == .working && features.animateStatusDot,
                          diameter: Style.dotSize)
                    .frame(width: Style.dotSize, height: Style.dotSize)
                    // Center the dot inside the ear.
                    .frame(width: NotchGeometry.collapsedEarWidth)
            }
        }
        .frame(maxHeight: .infinity)
        .accessibilityHidden(true)
    }
}
