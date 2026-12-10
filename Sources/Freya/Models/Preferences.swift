import Foundation

/// Everything the user can configure, except the API token (see `SecretStore`).
struct Preferences: Codable, Equatable {
    var ai = AIConfig()
    var personalization = Personalization()
    var features = FeatureFlags()
    var teleprompter = TeleprompterConfig()
    /// False until the settings window has been shown once (first launch).
    var hasOpenedSettings = false
    /// Turso database URL (e.g. `libsql://freya.turso.io`); `nil` keeps the database local. The token lives in the Keychain.
    var tursoURL: String?
    /// Slack channel (`#general` or an id) that shares go to. The bot token lives in the Keychain.
    var slackChannel: String?
    /// AI tools: in-app tool calling and the optional external MCP server.
    var aiTools = AIToolsConfig()
    /// Due-date reminders for cards.
    var reminders = RemindersConfig()
    /// External MCP servers Freya uses as a client (opt-in via `features.mcpClient`).
    var mcpServers: [MCPServerConfig] = []

    init() {}

    // Missing keys fall back to defaults, so older saved settings survive new fields.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ai = c.value(.ai, AIConfig())
        personalization = c.value(.personalization, Personalization())
        features = c.value(.features, FeatureFlags())
        teleprompter = c.value(.teleprompter, TeleprompterConfig())
        hasOpenedSettings = c.value(.hasOpenedSettings, false)
        tursoURL = try? c.decodeIfPresent(String.self, forKey: .tursoURL)
        slackChannel = try? c.decodeIfPresent(String.self, forKey: .slackChannel)
        aiTools = c.value(.aiTools, AIToolsConfig())
        reminders = c.value(.reminders, RemindersConfig())
        mcpServers = c.value(.mcpServers, [])
    }

    /// The notch behavior these preferences ask for.
    var behavior: NotchBehavior {
        var behavior = NotchBehavior.standard
        behavior.hoverDebounce = .milliseconds(personalization.hoverDelayMs)
        behavior.autoCollapseDelay = .seconds(personalization.autoCollapseSeconds)
        behavior.hoverToExpand = features.hoverToExpand
        behavior.autoCollapse = features.autoCollapse
        return behavior
    }
}

// MARK: - AI

struct AIConfig: Codable, Equatable {
    enum Provider: String, Codable, CaseIterable {
        case openAI
        case compatible
    }

    static let openAIBaseURL = "https://api.openai.com/v1"

    /// How much a reasoning model thinks before answering. `.auto` sends nothing: the model's own default.
    enum ReasoningEffort: String, Codable, CaseIterable {
        case auto, none, minimal, low, medium, high

        var label: String {
            switch self {
            case .auto: "Automatic (model default)"
            case .none: "None (fastest)"
            case .minimal: "Minimal"
            case .low: "Low"
            case .medium: "Medium"
            case .high: "High (slowest)"
            }
        }
    }

    /// Models that reason (gpt-5 family, o-series). Other models ignore or reject the setting, so it is not offered.
    static func supportsReasoning(model: String) -> Bool {
        let id = model.lowercased()
        return id.hasPrefix("gpt-5") || ["o1", "o3", "o4"].contains { id.hasPrefix($0) }
    }

    var provider: Provider = .openAI
    /// Used only with `.compatible` (Ollama, LM Studio, OpenRouter, Azure proxies…).
    var compatibleBaseURL = "http://localhost:11434/v1"
    var model = "gpt-4o-mini"
    var reasoningEffort = ReasoningEffort.auto

    /// What goes on the wire: nothing unless OpenAI is the provider, the model reasons and a level was chosen.
    var effectiveReasoningEffort: String? {
        guard provider == .openAI, reasoningEffort != .auto, Self.supportsReasoning(model: model) else { return nil }
        return reasoningEffort.rawValue
    }

    var baseURL: String { provider == .openAI ? Self.openAIBaseURL : compatibleBaseURL }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = c.value(.provider, Provider.openAI)
        compatibleBaseURL = c.value(.compatibleBaseURL, "http://localhost:11434/v1")
        model = c.value(.model, "gpt-4o-mini")
        reasoningEffort = c.value(.reasoningEffort, ReasoningEffort.auto)
    }
}

// MARK: - Personalization

struct Personalization: Codable, Equatable {
    enum DotColor: String, Codable, CaseIterable { case white, blue, green, purple, orange, pink }
    /// Language the assistant answers in. `.auto` adds nothing: the model follows the user's language.
    enum ResponseLanguage: String, Codable, CaseIterable {
        case auto, english, spanish, portuguese, french, german, italian

        var label: String {
            switch self {
            case .auto: "Automatic"
            case .english: "English"
            case .spanish: "Español"
            case .portuguese: "Português"
            case .french: "Français"
            case .german: "Deutsch"
            case .italian: "Italiano"
            }
        }

        var englishName: String? {
            self == .auto ? nil : String(describing: self).capitalized
        }
    }
    enum Appearance: String, Codable, CaseIterable { case system, light, dark }
    enum TextSize: String, Codable, CaseIterable {
        case small, medium, large
        var points: CGFloat {
            switch self {
            case .small: 12
            case .medium: 13
            case .large: 15
            }
        }
    }
    enum PanelSize: String, Codable, CaseIterable {
        case compact, standard, large
        var size: CGSize {
            switch self {
            case .compact: CGSize(width: 400, height: 220)
            case .standard: CGSize(width: 440, height: 260)
            case .large: CGSize(width: 520, height: 320)
            }
        }
    }

    static let defaultInstructions =
        "You are Freya, a concise and helpful assistant that lives in the Mac's notch. Keep answers short."

    var assistantInstructions = Self.defaultInstructions
    var appearance: Appearance = .system
    var language: ResponseLanguage = .auto
    var dotColor: DotColor = .white
    var textSize: TextSize = .medium
    var panelSize: PanelSize = .standard
    /// 50...600 ms
    var hoverDelayMs = 150
    /// 0.5...5 s
    var autoCollapseSeconds = 1.0

    init() {}

    /// The instructions with the language directive appended, as an addition to the system prompt.
    func applyingLanguage(to instructions: String) -> String {
        guard let name = language.englishName else { return instructions }
        let directive = "Always reply in \(name), whatever language the user writes in, unless they explicitly ask for another one."
        let base = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        return base.isEmpty ? directive : base + "\n\n" + directive
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        assistantInstructions = c.value(.assistantInstructions, Self.defaultInstructions)
        appearance = c.value(.appearance, Appearance.system)
        language = c.value(.language, ResponseLanguage.auto)
        dotColor = c.value(.dotColor, DotColor.white)
        textSize = c.value(.textSize, TextSize.medium)
        panelSize = c.value(.panelSize, PanelSize.standard)
        hoverDelayMs = c.value(.hoverDelayMs, 150)
        autoCollapseSeconds = c.value(.autoCollapseSeconds, 1.0)
    }
}

// MARK: - Teleprompter

struct TeleprompterConfig: Codable, Equatable {
    /// Scroll speed at 1.0x, in points per second.
    static let basePointsPerSecond = 26.0
    static let speedRange = 0.5...3.0
    static let speedStep = 0.25
    static let fontSizeRange = 16.0...40.0
    /// Seconds to wait after Start/Play before the text begins to scroll.
    static let startDelayRange = 0.0...10.0
    static let startDelayStep = 0.5
    static let defaultStartDelay = 2.0

    var script = ""
    /// Multiplier of the base speed.
    var speed = 1.0
    var fontSize = 22.0
    /// Seconds between starting to read and the text beginning to scroll.
    var startDelay = TeleprompterConfig.defaultStartDelay

    var pointsPerSecond: Double { Self.basePointsPerSecond * speed }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        script = c.value(.script, "")
        speed = c.value(.speed, 1.0).clamped(to: Self.speedRange)
        fontSize = c.value(.fontSize, 22.0).clamped(to: Self.fontSizeRange)
        startDelay = c.value(.startDelay, Self.defaultStartDelay).clamped(to: Self.startDelayRange)
    }
}

extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double { min(max(self, range.lowerBound), range.upperBound) }
}

// MARK: - Feature flags

struct FeatureFlags: Codable, Equatable {
    /// Hovering the collapsed notch expands it. A click always does.
    var hoverToExpand = true
    /// The expanded notch collapses itself shortly after the pointer leaves.
    var autoCollapse = true
    /// Show the status dot next to the camera while collapsed.
    var showStatusDot = true
    /// Pulse the dot while the assistant is thinking (a render-server animation; no CPU cost).
    var animateStatusDot = true
    /// Put the keyboard cursor in the prompt field as soon as the notch expands.
    var autoFocusInput = true
    /// Adds a teleprompter next to the chat in the notch.
    var teleprompter = true
    /// What happens with a finished AI reply (configured in Settings, not in each chat).
    var teleprompterReplies = ReplyAction.off
    /// While the script is on screen, clicks outside don't close the notch (Escape still does).
    var teleprompterStaysOpen = true
    /// Keep the notch out of screen sharing and recordings. It stays on your own screen and works the same.
    var hideFromScreenSharing = true
    /// Show replies as they arrive instead of all at once.
    var streamReplies = true
    /// Microphone button in the prompt bar (speech to text).
    var dictation = true
    /// Seconds of silence that end a phrase when dictating (1-6). Longer means fewer sentences cut in half.
    var dictationPause = FeatureFlags.defaultDictationPause
    static let defaultDictationPause = 3.0
    /// Send the prompt once the user stops talking.
    var dictationAutoSend = true
    /// In a voice conversation, read the reply aloud.
    var speakReplies = false
    /// Hold this key anywhere to talk to Freya.
    var pushToTalk = PushToTalkKey.rightOption
    /// Who turns speech into text and text into speech.
    var voiceEngine = VoiceEngine.openAI
    /// OpenAI voice used to read replies (OpenAI engine).
    var openAIVoice = "alloy"
    /// Language identifier for voice input (e.g. "es-ES"); empty follows the system.
    var dictationLanguage = ""
    /// Keep work entries, tasks and cron jobs in a local database (optionally synced with Turso). Opt-in.
    var workStore = false
    /// Open the main window (board and chat history) on launch and when Freya is opened again.
    var mainWindow = true
    /// Scheduled and manual automations (and shortcuts). User-created, so nothing runs until one exists.
    var automations = true
    /// Automation results delivered to the chat carry how they were produced, so follow-up questions work.
    var automationChatContext = true
    /// The assistant may look things up in your saved chats when the answer is not in the conversation (read-only;
    /// nothing is added to the prompt unless it does).
    var chatMemory = true
    /// Use external MCP servers as a client. Opt-in: stdio servers run local commands.
    var mcpClient = false
    /// Read and create calendar events (EventKit). Opt-in.
    var calendar = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hoverToExpand = c.value(.hoverToExpand, true)
        autoCollapse = c.value(.autoCollapse, true)
        showStatusDot = c.value(.showStatusDot, true)
        animateStatusDot = c.value(.animateStatusDot, true)
        autoFocusInput = c.value(.autoFocusInput, true)
        teleprompter = c.value(.teleprompter, true)
        teleprompterStaysOpen = c.value(.teleprompterStaysOpen, true)
        streamReplies = c.value(.streamReplies, true)
        hideFromScreenSharing = c.value(.hideFromScreenSharing, true)
        dictation = c.value(.dictation, true)
        dictationAutoSend = c.value(.dictationAutoSend, true)
        dictationPause = min(max(c.value(.dictationPause, Self.defaultDictationPause), 1), 6)
        speakReplies = c.value(.speakReplies, false)
        pushToTalk = c.value(.pushToTalk, .rightOption)
        voiceEngine = c.value(.voiceEngine, .openAI)
        openAIVoice = c.value(.openAIVoice, "alloy")
        dictationLanguage = c.value(.dictationLanguage, "")
        teleprompterReplies = c.value(.teleprompterReplies, .off)
        workStore = c.value(.workStore, false)
        mainWindow = c.value(.mainWindow, true)
        automations = c.value(.automations, true)
        automationChatContext = c.value(.automationChatContext, true)
        chatMemory = c.value(.chatMemory, true)
        mcpClient = c.value(.mcpClient, false)
        calendar = c.value(.calendar, false)
    }
}

/// Speech engine: Apple's on this Mac, or OpenAI's audio API (needs the API key; each phrase is sent to the server).
enum VoiceEngine: String, Codable, CaseIterable {
    case apple, openAI
}

/// How a finished AI reply can reach the teleprompter.
enum ReplyAction: String, Codable, CaseIterable {
    case off, automatic
}

private extension KeyedDecodingContainer {
    func value<T: Decodable>(_ key: Key, _ fallback: T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? fallback
    }
}
