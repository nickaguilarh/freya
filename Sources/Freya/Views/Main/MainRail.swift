import SwiftUI

/// The 76 px icon rail: one item per section (icon above a one-line label), Settings at the bottom.
struct MainRail: View {
    let sections: [MainSection]
    @Binding var selection: MainSection
    let onOpenSettings: () -> Void

    var body: some View {
        VStack(spacing: 3) {
            ForEach(sections) { section in
                RailItem(symbol: section.symbol, title: section.title, isSelected: selection == section) {
                    selection = section
                }
            }
            Spacer(minLength: 0)
            RailItem(symbol: "gearshape", title: "Settings", isSelected: false, action: onOpenSettings)
        }
        .padding(.top, 46)
        .padding(.bottom, 10)
        .padding(.horizontal, 6)
        .frame(width: 76)
        .frame(maxHeight: .infinity)
        .background(Color(red: 0.078, green: 0.078, blue: 0.086))
        .overlay(alignment: .trailing) { Rectangle().fill(.white.opacity(0.04)).frame(width: 1) }
    }
}

private struct RailItem: View {
    let symbol: String
    let title: String
    let isSelected: Bool
    var badge: Int = 0
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 16, weight: .regular))
                Text(title).font(.system(size: 10)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(isSelected ? Color.white : Color.secondary)
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background(background, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(alignment: .topTrailing) {
                if badge > 0 {
                    Text("\(badge)")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 14, minHeight: 14)
                        .background(Color(red: 1, green: 0.27, blue: 0.23), in: Capsule())
                        .padding(3)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var background: Color {
        if isSelected { return .accentColor }
        return isHovering ? .white.opacity(0.08) : .clear
    }
}
