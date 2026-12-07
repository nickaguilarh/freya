import SwiftUI

/// Root view: a pure-black shape that blends into the camera housing and morphs between the
/// collapsed notch and the expanded panel.
struct NotchRootView: View {
    let state: NotchState
    let settings: AppSettings
    let chat: ChatSession
    let modules: [any NotchModule]
    let onExpand: () -> Void
    let onSelectMode: (NotchMode) -> Void
    let onOpenSettings: () -> Void
    let onInteractionChange: (Interaction) -> Void

    private enum Style {
        static let collapsedCornerRadius: CGFloat = 12
        static let expandedCornerRadius: CGFloat = 20
        static let hairlineOpacity = 0.14
    }

    private var expanded: Bool { state.isExpanded }

    /// Square top corners (flush with the screen edge) and continuous rounded bottom corners.
    private var shape: UnevenRoundedRectangle {
        let radius = expanded ? Style.expandedCornerRadius : Style.collapsedCornerRadius
        return UnevenRoundedRectangle(topLeadingRadius: 0,
                                      bottomLeadingRadius: radius,
                                      bottomTrailingRadius: radius,
                                      topTrailingRadius: 0,
                                      style: .continuous)
    }

    var body: some View {
        // Positioned explicitly instead of with `alignment: .top`: during the resize SwiftUI
        // centered the shape vertically, which exposed the menu bar above it. Here its top
        // edge is always at y = 0, whatever the panel size is.
        GeometryReader { geo in
            notch
                .position(x: geo.size.width / 2, y: state.currentSize.height / 2)
        }
        .ignoresSafeArea()
    }

    private var notch: some View {
        ZStack(alignment: .top) {
            shape.fill(Color.black)

            if expanded {
                ExpandedNotchView(topInset: state.geometry.safeAreaTop,
                                  modules: modules,
                                  mode: state.mode,
                                  onSelectMode: onSelectMode,
                                  onOpenSettings: onOpenSettings,
                                  currentMode: { [state] in state.mode })
                    .transition(.opacity)
            } else {
                CollapsedNotchView(state: chat.dotState)
                    .transition(.opacity)
            }
        }
        .environment(\.notchSetInteraction, onInteractionChange)
        .environment(\.notchSelectMode, onSelectMode)
        .environment(settings)
        .frame(width: state.currentSize.width, height: state.currentSize.height)
        .clipShape(shape)
        .overlay(hairline)
        .contentShape(shape)
        .onTapGesture { if !expanded { onExpand() } }
        .animation(.easeInOut(duration: state.behavior.animationDuration), value: state.isExpanded)
    }

    /// 1 pt white border, visible only when expanded. The top 1 pt is masked out so no line
    /// shows against the menu bar.
    private var hairline: some View {
        shape
            .strokeBorder(Color.white.opacity(expanded ? Style.hairlineOpacity : 0), lineWidth: 1)
            .mask(VStack(spacing: 0) {
                Color.clear.frame(height: 1)
                Color.black
            })
    }
}
