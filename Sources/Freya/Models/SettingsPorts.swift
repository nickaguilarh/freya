import Foundation

/// Where preferences are persisted.
@MainActor
protocol PreferencesStore: AnyObject {
    func load() -> Preferences
    func save(_ preferences: Preferences)
}

/// Where the API token is kept. Real storage is the Keychain; the token never goes in preferences.
@MainActor
protocol SecretStore: AnyObject {
    func token() -> String?
    /// `nil` or empty removes the token.
    func setToken(_ token: String?) throws
}

/// In-memory stores for tests and for `--debug-*` runs, which must not touch real user data.
@MainActor
final class InMemoryPreferencesStore: PreferencesStore {
    private var stored: Preferences
    init(_ preferences: Preferences = Preferences()) { stored = preferences }
    func load() -> Preferences { stored }
    func save(_ preferences: Preferences) { stored = preferences }
}

@MainActor
final class InMemorySecretStore: SecretStore {
    private var value: String?
    init(token: String? = nil) { value = token }
    func token() -> String? { value }
    func setToken(_ token: String?) throws { value = (token?.isEmpty == false) ? token : nil }
}
