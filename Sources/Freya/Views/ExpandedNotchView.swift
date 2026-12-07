import SwiftUI

/// Expanded content: the active module, a mode switcher and a settings gear in the top row, beside
/// the camera cutout. That row is as tall as the notch and its sides are visible, so the controls
/// cost no vertical space.
struct ExpandedNotchView: View {
    /// Height of the camera cutout; content starts below it so nothing overlaps the camera.
    let topInset: CGFloat
    let modules: [any NotchModule]
    let mode: NotchMode
    let onSelectMode: (NotchMode) -> Void
    let onOpenSettings: () -> Void
    /// The mode on screen right now (read when called, not when the view was built).
    let currentMode: () -> NotchMode

    @Environment(\.notchSetInteraction) private var reportInteraction

    private enum Style {
        static let padding: CGFloat = 16
        static let buttonSize: CGFloat = 24
        static let edgeInset: CGFloat = 14
    }

    private var active: (any NotchModule)? { modules.first { $0.mode == mode } ?? modules.first }

    var body: some View {
        ModuleContainer {
            if let active {
                active.makeView()
                    .id(active.mode) // a fresh view (and state) per mode
                    // A module that is being replaced can still report late; ignore it, or it would
                    // undo the interaction the new module just set.
                    .environment(\.notchSetInteraction) { [currentMode, reportInteraction, module = active.mode] interaction in
                        if currentMode() == module { reportInteraction(interaction) }
                    }
            }
        }
        .padding(.top, topInset + 4)
        .padding([.horizontal, .bottom], Style.padding)
        .overlay(alignment: .topLeading) { if modules.count > 1 { modeSwitcher } }
        .overlay(alignment: .topTrailing) { settingsButton }
    }

    private var modeSwitcher: some View {
        HStack(spacing: 2) {
            ForEach(modules, id: \.mode) { module in
                let selected = module.mode == mode
                Button { onSelectMode(module.mode) } label: {
                    Image(systemName: module.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(selected ? 0.95 : 0.4))
                        .frame(width: Style.buttonSize, height: Style.buttonSize)
                        .background(.white.opacity(selected ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(module.title)
                .accessibilityLabel(module.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .frame(height: topInset)
        .padding(.leading, Style.edgeInset)
    }

    private var settingsButton: some View {
        Button(action: onOpenSettings) {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
                .frame(width: Style.buttonSize, height: Style.buttonSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Settings")
        // Vertically centered in the notch-height row, away from the camera.
        .frame(height: topInset)
        .padding(.trailing, Style.edgeInset)
    }
}
