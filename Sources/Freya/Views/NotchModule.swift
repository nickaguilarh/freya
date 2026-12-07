import SwiftUI

/// A feature that lives in the expanded notch (chat, teleprompter; audio, OCR… later).
/// The composition root picks the modules and hands them to the window.
@MainActor
protocol NotchModule {
    var mode: NotchMode { get }
    /// SF Symbol for the mode switcher.
    var symbol: String { get }
    var title: String { get }
    func makeView() -> AnyView
}

/// Modules call this to say how much they need the notch to stay open (see `Interaction`).
/// Injected into the environment by `NotchRootView`.
private struct SetInteractionKey: EnvironmentKey {
    static let defaultValue: (Interaction) -> Void = { _ in }
}

/// Modules call this to switch the notch to another mode (e.g. chat sends a reply to the teleprompter).
private struct SelectModeKey: EnvironmentKey {
    static let defaultValue: (NotchMode) -> Void = { _ in }
}

extension EnvironmentValues {
    var notchSelectMode: (NotchMode) -> Void {
        get { self[SelectModeKey.self] }
        set { self[SelectModeKey.self] = newValue }
    }

    var notchSetInteraction: (Interaction) -> Void {
        get { self[SetInteractionKey.self] }
        set { self[SetInteractionKey.self] = newValue }
    }
}
