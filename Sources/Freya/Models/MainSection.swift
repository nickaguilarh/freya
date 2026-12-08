import Foundation

/// The areas of the main window, shown as its rail.
enum MainSection: String, CaseIterable, Identifiable {
    case tasks, history, integrations

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tasks: "Tasks"
        case .history: "History"
        case .integrations: "Integrations"
        }
    }

    /// SF Symbol name.
    var symbol: String {
        switch self {
        case .tasks: "rectangle.split.3x1"
        case .history: "clock.arrow.circlepath"
        case .integrations: "puzzlepiece.extension"
        }
    }

    /// Whether the section shows the contextual panel (boards, views) between the rail and the content.
    var hasPanel: Bool { self == .tasks }

    /// Whether the section is available with these flags. All are always on for now; a future
    /// section that sits behind a flag answers here.
    func isEnabled(in features: FeatureFlags) -> Bool {
        switch self {
        case .tasks, .history, .integrations: true
        }
    }

    /// The sections to show in the rail.
    static func enabled(in features: FeatureFlags) -> [MainSection] {
        allCases.filter { $0.isEnabled(in: features) }
    }
}
