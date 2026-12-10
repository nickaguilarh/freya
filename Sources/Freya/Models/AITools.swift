import Foundation

/// One tool the AI can call. `inputSchemaJSON` is a JSON Schema object (as text, so the type stays
/// `Sendable`), used as-is for OpenAI function calling and for MCP `tools/list`.
struct AIToolSpec: Equatable, Sendable {
    var name: String
    var description: String
    var inputSchemaJSON: String
    /// True when the tool changes nothing (MCP `readOnlyHint`).
    var readOnly: Bool
}

struct AIToolResult: Equatable, Sendable {
    var text: String
    var isError: Bool

    static func ok(_ text: String) -> AIToolResult { .init(text: text, isError: false) }
    static func failure(_ text: String) -> AIToolResult { .init(text: text, isError: true) }
}

/// Port: anything that can list and run tools. The in-app assistant (OpenAI function calling) and the
/// external MCP server both consume this, so they never disagree about what exists.
@MainActor
protocol AIToolRunning: AnyObject {
    var tools: [AIToolSpec] { get }
    /// Never throws: bad names, bad arguments and failures come back as `isError` results, so the
    /// model can read them and retry.
    func call(name: String, argumentsJSON: String) async -> AIToolResult
}

/// A group of related tools (the board, later Slack, the work log...). Add a capability by writing a
/// provider and registering it in `AppDelegate`; neither the chat nor the MCP server changes.
@MainActor
protocol AIToolProvider: AIToolRunning {
    /// Stable id (`board`), used in settings to switch the group on or off.
    var id: String { get }
    /// Shown in settings.
    var title: String { get }
}

/// Combines providers into one `AIToolRunning`. Routes a call by tool name; a provider switched off in
/// settings contributes no tools and its calls are refused. Tool names must be unique across providers
/// (prefix them with the group, e.g. `board_create_card`); a duplicate is dropped, first one wins.
@MainActor
final class AIToolRegistry: AIToolRunning {
    private var providers: [any AIToolProvider] = []
    private let isEnabled: (String) -> Bool

    /// `isEnabled` is read on every call, so settings changes apply at once.
    init(isEnabled: @escaping (String) -> Bool = { _ in true }) {
        self.isEnabled = isEnabled
    }

    func register(_ provider: any AIToolProvider) {
        providers.removeAll { $0.id == provider.id }
        providers.append(provider)
    }

    /// Removes a provider (used for dynamic ones, like an external MCP server that was switched off).
    func unregister(id: String) {
        providers.removeAll { $0.id == id }
    }

    /// Ids and titles of the registered groups, for the settings screen.
    var groups: [(id: String, title: String)] { providers.map { ($0.id, $0.title) } }

    var tools: [AIToolSpec] {
        var seen = Set<String>()
        return activeProviders.flatMap(\.tools).filter { seen.insert($0.name).inserted }
    }

    func call(name: String, argumentsJSON: String) async -> AIToolResult {
        for provider in activeProviders where provider.tools.contains(where: { $0.name == name }) {
            return await provider.call(name: name, argumentsJSON: argumentsJSON)
        }
        return .failure("Unknown tool '\(name)'.")
    }

    private var activeProviders: [any AIToolProvider] { providers.filter { isEnabled($0.id) } }
}

/// Settings of the AI tools (not tied to any one provider).
struct AIToolsConfig: Codable, Equatable {
    static let defaultPort = 8765
    static let portRange = 1024...65535

    /// The in-app assistant may call tools (OpenAI function calling).
    var assistantEnabled = true
    /// Expose the tools as an MCP server on localhost for other apps (Claude Code, Cursor...). Opt-in.
    var externalEnabled = false
    var port = AIToolsConfig.defaultPort
    /// Provider ids switched off (applies to both the assistant and MCP). Empty = all on.
    var disabledProviders: [String] = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        assistantEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .assistantEnabled)) ?? true
        externalEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .externalEnabled)) ?? false
        let decoded = (try? c.decodeIfPresent(Int.self, forKey: .port)) ?? Self.defaultPort
        port = Self.portRange.contains(decoded) ? decoded : Self.defaultPort
        disabledProviders = (try? c.decodeIfPresent([String].self, forKey: .disabledProviders)) ?? []
    }
}
