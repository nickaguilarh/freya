import Foundation

/// Port: secrets addressed by a key (one per external MCP server). Values are never logged or put in
/// preferences. Defined by the inner layer; the Keychain adapter lives in `Storage/`.
@MainActor
protocol KeyedSecretStore: AnyObject {
    func secret(for key: String) -> String?
    func setSecret(_ value: String, for key: String) throws
    func removeSecret(for key: String)
}

/// In-memory fake for tests and `--debug-*` runs.
@MainActor
final class InMemoryKeyedSecretStore: KeyedSecretStore {
    private var values: [String: String]

    init(_ values: [String: String] = [:]) { self.values = values }

    func secret(for key: String) -> String? { values[key] }
    func setSecret(_ value: String, for key: String) throws { values[key] = value }
    func removeSecret(for key: String) { values[key] = nil }
}
