import SwiftUI

/// Maps personalization choices (plain values in the core) to SwiftUI colors.
extension Personalization.DotColor {
    var color: Color {
        switch self {
        case .white: .white
        case .blue: .blue
        case .green: .green
        case .purple: .purple
        case .orange: .orange
        case .pink: .pink
        }
    }

    var label: String { rawValue.capitalized }
}
