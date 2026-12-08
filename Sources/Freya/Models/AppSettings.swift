import Foundation
import Observation

/// What the assistant client needs for one request.
struct AssistantRequestConfig: Equatable {
    var baseURL: String
    var model: String
    var instructions: String
    var stream: Bool
    /// OpenAI itself needs a token; local OpenAI-compatible servers usually don't.
    var requiresToken: Bool
    /// OpenAI's model list also holds embeddings, speech and image models; hide those.
    /// Compatible servers list only what they serve, so those are shown as they come.
    var onlyChatModels = false
}

/// Observable settings shared by the views, the notch and the AI client.
@Observable
@MainActor
final class AppSettings {
    private(set) var preferences: Preferences
    /// Cached so views don't hit the Keychain on every redraw. Call `refreshTokenState()` when needed.
    private(set) var hasToken = false
    /// Same, for the Turso auth token.
    private(set) var hasTursoToken = false
    /// Same, for the Slack bot token.
    private(set) var hasSlackToken = false

    /// Called after every change, so the notch can apply it live.
    @ObservationIgnored var onChange: ((Preferences) -> Void)?
    @ObservationIgnored private let store: PreferencesStore
    @ObservationIgnored private let secrets: SecretStore
    @ObservationIgnored private let tursoSecrets: SecretStore
    @ObservationIgnored private let slackSecrets: SecretStore

    init(store: PreferencesStore, secrets: SecretStore, tursoSecrets: SecretStore? = nil, slackSecrets: SecretStore? = nil) {
        self.store = store
        self.secrets = secrets
        self.tursoSecrets = tursoSecrets ?? InMemorySecretStore()
        self.slackSecrets = slackSecrets ?? InMemorySecretStore()
        preferences = store.load()
    }

    func update(_ change: (inout Preferences) -> Void) {
        var updated = preferences
        change(&updated)
        guard updated != preferences else { return }
        preferences = updated
        store.save(updated)
        onChange?(updated)
    }

    /// Restores the defaults. It's still not the first launch, so the welcome doesn't come back.
    func reset() {
        update {
            let seen = $0.hasOpenedSettings
            $0 = Preferences()
            $0.hasOpenedSettings = seen
        }
    }

    /// True exactly once, on the first launch: the caller should then open the settings window.
    func consumeFirstRun() -> Bool {
        guard !preferences.hasOpenedSettings else { return false }
        update { $0.hasOpenedSettings = true }
        return true
    }

    // MARK: Token

    func token() -> String? { secrets.token() }

    func refreshTokenState() {
        hasToken = secrets.token()?.isEmpty == false
    }

    func saveToken(_ token: String) throws {
        try secrets.setToken(token.trimmingCharacters(in: .whitespacesAndNewlines))
        refreshTokenState()
    }

    func clearToken() throws {
        try secrets.setToken(nil)
        refreshTokenState()
    }

    // MARK: Turso token

    func tursoToken() -> String? { tursoSecrets.token() }

    func refreshTursoTokenState() {
        hasTursoToken = tursoSecrets.token()?.isEmpty == false
    }

    func saveTursoToken(_ token: String) throws {
        try tursoSecrets.setToken(token.trimmingCharacters(in: .whitespacesAndNewlines))
        refreshTursoTokenState()
    }

    func clearTursoToken() throws {
        try tursoSecrets.setToken(nil)
        refreshTursoTokenState()
    }

    // MARK: Slack token

    func slackToken() -> String? { slackSecrets.token() }

    func refreshSlackTokenState() {
        hasSlackToken = slackSecrets.token()?.isEmpty == false
    }

    func saveSlackToken(_ token: String) throws {
        try slackSecrets.setToken(token.trimmingCharacters(in: .whitespacesAndNewlines))
        refreshSlackTokenState()
    }

    func clearSlackToken() throws {
        try slackSecrets.setToken(nil)
        refreshSlackTokenState()
    }

    // MARK: Assistant

    var assistantConfig: AssistantRequestConfig {
        AssistantRequestConfig(baseURL: preferences.ai.baseURL,
                               model: preferences.ai.model,
                               instructions: preferences.personalization.assistantInstructions,
                               stream: preferences.features.streamReplies,
                               requiresToken: preferences.ai.provider == .openAI,
                               onlyChatModels: preferences.ai.provider == .openAI)
    }
}
