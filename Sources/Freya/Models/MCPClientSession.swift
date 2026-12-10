import Foundation
import Observation

/// Use case: keeps Freya connected to the external MCP servers the user configured and registers their
/// tools in the shared `AIToolRegistry`. No polling: it reconnects only on `apply`, or inside a provider
/// when a call finds the connection dead (one retry).
@Observable
@MainActor
final class MCPClientSession {
    enum Status: Equatable {
        case idle
        case connecting
        case connected(toolCount: Int)
        case failed(String)
        /// The server answered 401: the user has to press Sign in. Never opens a browser by itself.
        case signInRequired
    }

    private(set) var statuses: [UUID: Status] = [:]
    /// Tool names found by the last `test`, for the add-server sheet.
    private(set) var lastTestTools: [String] = []

    @ObservationIgnored private let registry: AIToolRegistry
    @ObservationIgnored private let secrets: any KeyedSecretStore
    @ObservationIgnored private let auth: (any MCPOAuthAuthorizing)?
    @ObservationIgnored private let makeTransport: (MCPServerConfig, [String: String]) -> any MCPClientTransport
    @ObservationIgnored private var providers: [UUID: ExternalMCPProvider] = [:]
    @ObservationIgnored private var configs: [UUID: MCPServerConfig] = [:]
    /// Connection attempts in flight: a newer `apply` for the same config does not start a second one.
    @ObservationIgnored private var attempts: [UUID: (token: UUID, config: MCPServerConfig)] = [:]

    init(registry: AIToolRegistry, secrets: any KeyedSecretStore, auth: (any MCPOAuthAuthorizing)? = nil,
         makeTransport: @escaping (MCPServerConfig, [String: String]) -> any MCPClientTransport) {
        self.registry = registry
        self.secrets = secrets
        self.auth = auth
        self.makeTransport = makeTransport
    }

    func status(of id: UUID) -> Status { statuses[id] ?? .idle }

    /// Reconciles the connections with the settings. One server failing never affects the others.
    func apply(servers: [MCPServerConfig], enabled: Bool) async {
        let wanted = enabled ? servers.filter(\.isEnabled) : []
        let wantedIDs = Set(wanted.map(\.id))
        for id in Set(providers.keys).union(attempts.keys).union(statuses.keys) where !wantedIDs.contains(id) {
            teardown(id)
        }

        var pending: [MCPServerConfig] = []
        for server in wanted {
            if attempts[server.id]?.config == server { continue }
            if providers[server.id] != nil, configs[server.id] == server, case .connected = status(of: server.id) { continue }
            teardown(server.id)
            statuses[server.id] = .connecting
            attempts[server.id] = (UUID(), server)
            pending.append(server)
        }

        await withTaskGroup(of: Void.self) { group in
            for server in pending {
                guard let token = attempts[server.id]?.token else { continue }
                group.addTask { @MainActor in await self.connect(server, token: token) }
            }
        }
    }

    /// Connects, lists the tools and closes. Registers nothing.
    func test(_ config: MCPServerConfig) async -> Status {
        let provider = makeProvider(config)
        lastTestTools = []
        defer { provider.close() }
        do {
            try await provider.connect()
            lastTestTools = provider.tools.map(\.name)
            return .connected(toolCount: provider.tools.count)
        } catch {
            return Self.status(for: error)
        }
    }

    /// Stores env vars (stdio) or headers (http) for a server as one JSON secret. An empty dictionary
    /// removes it. Takes effect on the next connection (`apply`).
    func setSecrets(_ json: [String: String], for id: UUID) throws {
        if json.isEmpty {
            secrets.removeSecret(for: id.uuidString)
            return
        }
        let data = try JSONSerialization.data(withJSONObject: json)
        try secrets.setSecret(String(decoding: data, as: UTF8.self), for: id.uuidString)
    }

    /// Names only, never values.
    func secretKeys(for id: UUID) -> [String] { loadSecrets(for: id).keys.sorted() }

    /// Disconnects, unregisters and deletes the secrets of a server.
    func removeServer(id: UUID) {
        teardown(id)
        secrets.removeSecret(for: id.uuidString)
        secrets.removeSecret(for: MCPOAuthWire.clientSecretKey(id))
        auth?.signOut(serverID: id)
    }

    // MARK: OAuth

    /// The client secret of a pre-registered OAuth client (Slack needs one). Keychain only; empty removes it.
    func setOAuthClientSecret(_ value: String, for id: UUID) throws {
        let key = MCPOAuthWire.clientSecretKey(id)
        if value.isEmpty { secrets.removeSecret(for: key) } else { try secrets.setSecret(value, for: key) }
    }

    var supportsSignIn: Bool { auth != nil }
    func isSignedIn(_ id: UUID) -> Bool { auth?.isSignedIn(serverID: id) ?? false }

    /// Opens the browser for an HTTP server and, once signed in, reconnects that server right away
    /// (preferences did not change, so nothing else would). Only ever called from a button.
    func signIn(_ server: MCPServerConfig) async {
        guard let auth, case .http(let url) = server.transport else { return }
        statuses[server.id] = .connecting
        do {
            try await auth.signIn(serverID: server.id, url: url, client: server.oauth)
        } catch {
            statuses[server.id] = .failed(Self.describe(error))
            return
        }
        guard server.isEnabled else {
            statuses[server.id] = nil
            return
        }
        teardown(server.id)
        statuses[server.id] = .connecting
        let token = UUID()
        attempts[server.id] = (token, server)
        await connect(server, token: token)
    }

    /// Forgets the tokens and disconnects the server.
    func signOut(_ server: MCPServerConfig) {
        auth?.signOut(serverID: server.id)
        teardown(server.id)
        if server.isEnabled { statuses[server.id] = .signInRequired }
    }

    // MARK: Private

    private func connect(_ server: MCPServerConfig, token: UUID) async {
        let provider = makeProvider(server)
        do {
            try await provider.connect()
        } catch {
            provider.close()
            if attempts[server.id]?.token == token {
                attempts[server.id] = nil
                statuses[server.id] = Self.status(for: error)
            }
            return
        }
        guard attempts[server.id]?.token == token else {
            provider.close() // removed or replaced while connecting
            return
        }
        attempts[server.id] = nil
        providers[server.id] = provider
        configs[server.id] = server
        registry.register(provider)
        statuses[server.id] = .connected(toolCount: provider.tools.count)
    }

    private func teardown(_ id: UUID) {
        if let provider = providers.removeValue(forKey: id) {
            registry.unregister(id: provider.id)
            provider.close()
        }
        configs[id] = nil
        attempts[id] = nil
        statuses[id] = nil
    }

    private func makeProvider(_ config: MCPServerConfig) -> ExternalMCPProvider {
        let env = loadSecrets(for: config.id)
        let factory = makeTransport
        return ExternalMCPProvider(config: config) { factory(config, env) }
    }

    private func loadSecrets(for id: UUID) -> [String: String] {
        guard let text = secrets.secret(for: id.uuidString),
              let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: String] else { return [:] }
        return object
    }

    private static func status(for error: Error) -> Status {
        if case MCPTransportError.unauthorized = error { return .signInRequired }
        return .failed(describe(error))
    }

    private static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
