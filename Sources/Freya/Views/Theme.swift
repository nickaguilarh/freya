import AppKit
import SwiftUI

/// Adaptive surfaces for the main and settings windows. The notch panel is always dark and
/// does not use these.
enum Theme {
    private static func dynamic(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    /// An overlay that lightens on dark and darkens on light.
    private static func overlay(_ opacity: Double) -> Color {
        dynamic(dark: NSColor.white.withAlphaComponent(opacity),
                light: NSColor.black.withAlphaComponent(opacity * 0.85))
    }

    static let window = dynamic(dark: NSColor(red: 0.11, green: 0.11, blue: 0.118, alpha: 1),
                                light: NSColor(white: 0.90, alpha: 1))
    static let rail = dynamic(dark: NSColor(red: 0.078, green: 0.078, blue: 0.086, alpha: 1),
                              light: NSColor(white: 0.845, alpha: 1))
    static let panel = dynamic(dark: NSColor(red: 0.137, green: 0.137, blue: 0.145, alpha: 1),
                               light: NSColor(white: 0.875, alpha: 1))
    static let card = dynamic(dark: NSColor(white: 0.17, alpha: 1), light: NSColor(white: 0.94, alpha: 1))

    static let subtle = overlay(0.05)
    static let fill = overlay(0.08)
    static let strong = overlay(0.11)
    static let hairline = overlay(0.09)
    static let field = overlay(0.06)
}

extension Personalization.Appearance {
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    var label: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

extension View {
    /// A keyboard shortcut for an action that has no visible button of its own (for example a menu).
    func hiddenShortcut(_ key: KeyEquivalent, modifiers: EventModifiers = .command, action: @escaping () -> Void) -> some View {
        background {
            Button("", action: action)
                .keyboardShortcut(key, modifiers: modifiers)
                .opacity(0).frame(width: 0, height: 0).allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    /// A rounded grouped surface for form sections.
    func cardStyle() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.hairline))
    }
}

extension View {
    /// Asks before throwing away edits. Used by the editors whose Cancel (and Esc) would otherwise lose them silently.
    func discardChangesConfirmation(isPresented: Binding<Bool>, onDiscard: @escaping () -> Void) -> some View {
        confirmationDialog("Discard your changes?", isPresented: isPresented, titleVisibility: .visible) {
            Button("Discard changes", role: .destructive, action: onDiscard)
            Button("Keep editing", role: .cancel) {}
        } message: {
            Text("You changed this form and have not saved it.")
        }
    }
}
