import Foundation

/// Developer launch arguments. Any `--debug-*` run uses in-memory storage, so it never touches the
/// real preferences or Keychain.
///
///     --debug-expand          expand after 2 s, collapse 3 s later
///     --debug-hold            ...and stay open (also turns auto-collapse off)
///     --debug-settings        open the settings window on launch
///     --debug-main            open the main window on launch (it stays closed in other debug runs)
///     --debug-section=NAME    with --debug-main: open the main window on tasks, history, automations, projects or integrations
///     --debug-appearance=NAME start with the system, light or dark appearance
///     --debug-pane=NAME       with --debug-settings: ai, personalization, features or about
///     --debug-base-url=URL    use an OpenAI-compatible server at URL
///     --debug-no-stream       disable streaming
///     --debug-mode=NAME       with --debug-expand: start in chat or teleprompter
///     --debug-prompt          with --debug-mode=teleprompter: start reading a sample script
///     --debug-short           with --debug-prompt: a short script at top speed, to see the end of the reading
///     --debug-send=TEXT       send TEXT as the first message
struct DebugOptions {
    let expand: Bool
    let hold: Bool
    let openSettings: Bool
    let openMain: Bool
    let pane: String?
    let section: MainSection?
    let appearance: Personalization.Appearance?
    let baseURL: String?
    let noStream: Bool
    let repliesAuto: Bool
    /// Don't force a collapse at the end of the script; the notch's own rules decide.
    let keepOpen: Bool
    let mode: NotchMode
    let prompt: Bool
    let short: Bool
    let message: String?

    /// True if any `--debug-*` argument is present.
    let isActive: Bool

    init(arguments: [String]) {
        func value(_ name: String) -> String? {
            arguments.first { $0.hasPrefix("--\(name)=") }.map { String($0.dropFirst(name.count + 3)) }
        }
        expand = arguments.contains("--debug-expand")
        hold = arguments.contains("--debug-hold")
        openSettings = arguments.contains("--debug-settings")
        openMain = arguments.contains("--debug-main")
        pane = value("debug-pane")
        section = value("debug-section").flatMap(MainSection.init(rawValue:))
        appearance = value("debug-appearance").flatMap(Personalization.Appearance.init(rawValue:))
        baseURL = value("debug-base-url")
        noStream = arguments.contains("--debug-no-stream")
        repliesAuto = arguments.contains("--debug-replies-auto")
        keepOpen = arguments.contains("--debug-keep-open")
        mode = value("debug-mode").flatMap(NotchMode.init(rawValue:)) ?? .chat
        prompt = arguments.contains("--debug-prompt")
        short = arguments.contains("--debug-short")
        message = value("debug-send")
        isActive = arguments.contains { $0.hasPrefix("--debug") }
    }

    /// Preferences for a debug run, built from the flags above.
    var preferences: Preferences {
        var preferences = Preferences()
        if let appearance { preferences.personalization.appearance = appearance }
        preferences.hasOpenedSettings = true // debug runs skip the first-launch welcome
        if let baseURL {
            preferences.ai.provider = .compatible
            preferences.ai.compatibleBaseURL = baseURL
            preferences.ai.model = "mock"
        }
        if repliesAuto { preferences.features.teleprompterReplies = .automatic }
        if noStream { preferences.features.streamReplies = false }
        if mode == .teleprompter { preferences.teleprompter.script = Self.sampleScript }
        if short {
            preferences.teleprompter.script = Self.sampleScript.components(separatedBy: "\n\n").prefix(2).joined(separator: "\n\n")
            preferences.teleprompter.speed = TeleprompterConfig.speedRange.upperBound
            preferences.teleprompter.startDelay = 0
        }
        if hold { preferences.features.autoCollapse = false }
        preferences.features.hideFromScreenSharing = false // so screencapture can see the notch
        return preferences
    }
}

extension DebugOptions {
    /// Long enough (about 900 words) to need several text layers.
    static let sampleScript: String = {
        let paragraph = "Welcome to Freya. This is a sample script for the teleprompter, so you can check the size, the speed and the fading at the edges. " +
            "Look at the camera while you read. Keep a steady pace, breathe between sentences, and let the words come to you instead of chasing them across the screen."
        return (1...6).map { "Part \($0). " + paragraph + " " + paragraph }.joined(separator: "\n\n")
    }()
}
