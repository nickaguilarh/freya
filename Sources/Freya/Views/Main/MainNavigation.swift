import Observation

/// Lets code outside the main window (a clicked notification) ask it to show a section.
@Observable
@MainActor
final class MainNavigation {
    var requested: MainSection?
    init() {}
}
