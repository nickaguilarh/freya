import Foundation

/// The areas of the main window, shown as its rail.
enum MainSection: String, CaseIterable, Identifiable {
    case tasks, history, automations, projects, integrations

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tasks: "Tasks"
        case .history: "History"
        case .automations: "Automations"
        case .projects: "Projects"
        case .integrations: "Integrations"
        }
    }

    /// SF Symbol name.
    var symbol: String {
        switch self {
        case .tasks: "rectangle.split.3x1"
        case .history: "clock.arrow.circlepath"
        case .automations: "bolt.badge.clock"
        case .projects: "folder"
        case .integrations: "puzzlepiece.extension"
        }
    }

    /// Whether the section shows the contextual panel (boards, views) between the rail and the content.
    var hasPanel: Bool { self == .tasks }

    /// Whether the section is available with these flags. Projects only hold configuration, so they are always on.
    func isEnabled(in features: FeatureFlags) -> Bool {
        switch self {
        case .automations: features.automations
        case .tasks, .history, .projects, .integrations: true
        }
    }

    /// The sections to show in the rail.
    static func enabled(in features: FeatureFlags) -> [MainSection] {
        allCases.filter { $0.isEnabled(in: features) }
    }
}
