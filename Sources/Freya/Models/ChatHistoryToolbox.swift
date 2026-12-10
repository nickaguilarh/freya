import Foundation

/// The assistant's memory: read-only tools over the saved chats. Nothing is added to the prompt; the model calls
/// these only when the answer is not in the current conversation, so the standing cost is two short tool schemas.
///
/// - `memory_search` without a query returns the map (newest chats, one short line each); with a query it returns
///   the best matching messages as short snippets.
/// - `memory_read` returns the latest messages of one chat.
///
/// It reads through the `ChatHistoryStore` and `ChatSearchStore` ports and never changes anything.
@MainActor
final class ChatHistoryToolbox: AIToolProvider {
    static let prefix = "memory_"
    let id = "memory"
    let title = "Chat memory"

    let tools: [AIToolSpec]
    private let history: any ChatHistoryStore
    private let search: any ChatSearchStore
    private let isEnabled: () -> Bool
    /// The chat in progress: it is the question being asked, so it never answers itself.
    private let currentChat: () -> UUID?

    /// Lines of the map, matches of a search and characters kept per message: the caps that keep a call cheap.
    static let mapSize = 15
    static let maxMatches = 8
    static let messageClip = 600

    init(history: any ChatHistoryStore, search: any ChatSearchStore, isEnabled: @escaping () -> Bool = { true },
         currentChat: @escaping () -> UUID? = { nil }) {
        self.currentChat = currentChat
        self.history = history
        self.search = search
        self.isEnabled = isEnabled
        self.tools = Self.specs()
    }

    func call(name: String, argumentsJSON: String) async -> AIToolResult {
        guard name.hasPrefix(Self.prefix), tools.contains(where: { $0.name == name }) else {
            return .failure("Unknown tool '\(name)'. Available tools: \(tools.map(\.name).joined(separator: ", ")).")
        }
        guard isEnabled() else { return .failure("Chat memory is turned off in Freya's settings.") }
        do {
            let args = try ToolArgs(json: argumentsJSON)
            switch String(name.dropFirst(Self.prefix.count)) {
            case "search": return try await searchOrMap(args)
            case "read": return try await read(args)
            default: return .failure("Unknown tool '\(name)'.")
            }
        } catch let error as ToolArgError {
            return .failure(error.message)
        } catch {
            return .failure("Could not read the chat memory: \(error.localizedDescription)")
        }
    }

    // MARK: - Use cases

    private func searchOrMap(_ args: ToolArgs) async throws -> AIToolResult {
        let query = try args.optionalString("query")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if query.isEmpty {
            let limit = min(max(try args.optionalInt("limit") ?? Self.mapSize, 1), 40)
            let current = currentChat()
            let chats = try await history.conversations().filter { $0.id != current }
            let lines = chats.prefix(limit).map { "\(Self.short($0.id)) | \(Self.day($0.updatedAt)) | \(Self.clip($0.title, 70))" }
            return .ok(try ToolArgs.encode(["chats": lines, "total": chats.count,
                                            "hint": "Pass a query to search message text, or memory_read with a chat id."]))
        }
        guard !ChatSearchQuery.terms(query).isEmpty else { throw ToolArgError("The query needs at least one word of 2+ letters or digits.") }
        let limit = min(max(try args.optionalInt("limit") ?? Self.maxMatches, 1), 20)
        let current = currentChat()
        let found = try await search.searchMessages(query: query, limit: limit + 5)
        let hits = Array(found.filter { $0.conversationID != current }.prefix(limit))
        let lines = hits.map { "\(Self.short($0.conversationID)) | \(Self.day($0.at)) | \($0.role) | \(Self.clip($0.snippet, 200))" }
        let hint = hits.isEmpty ? "Nothing found: try other words or a shorter word (matching is by prefix)."
                                : "Use memory_read with the id to see more."
        return .ok(try ToolArgs.encode(["matches": lines, "hint": hint]))
    }

    private func read(_ args: ToolArgs) async throws -> AIToolResult {
        let reference = try args.string("chat_id", trimmed: true, nonEmpty: true).lowercased()
        let chats = try await history.conversations()
        let matches = chats.filter { $0.id.uuidString.lowercased().hasPrefix(reference) }
        guard let chat = matches.first else {
            throw ToolArgError("No chat with id '\(reference)'. Call memory_search to see the ids.")
        }
        if matches.count > 1 { throw ToolArgError("'\(reference)' matches \(matches.count) chats: use more characters of the id.") }
        let limit = min(max(try args.optionalInt("limit") ?? 20, 1), 60)
        let withContext = try args.optionalBool("include_context") ?? false
        let messages = try await history.messages(conversationID: chat.id).filter { $0.role != "error" }
        let lines = messages.suffix(limit).map { message -> String in
            var line = "[\(message.role) \(Self.day(message.createdAt))] \(Self.clip(message.text, Self.messageClip))"
            if message.context?.isEmpty == false { line += withContext ? "\n  context: \(Self.clip(message.context ?? "", 2500))" : "  (has run context)" }
            return line
        }
        return .ok(try ToolArgs.encode(["chat": chat.title, "messages_total": messages.count, "messages": lines]))
    }

    // MARK: - Helpers

    private static func short(_ id: UUID) -> String { String(id.uuidString.lowercased().prefix(8)) }

    private static func day(_ date: Date) -> String { date.formatted(.iso8601.year().month().day()) }

    /// One line, at most `limit` characters.
    static func clip(_ text: String, _ limit: Int) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
    }

    private static func specs() -> [AIToolSpec] {
        func spec(_ name: String, _ text: String, _ props: [String: [String: Any]], _ required: [String]) -> AIToolSpec {
            ToolArgs.spec(prefix + name, text, props, required, readOnly: true)
        }
        return [
            spec("search", "Search Freya's own saved chats with the user (not Slack, Notion or other services). Use it first when the user asks "
                 + "what we talked about or said before. Without 'query' (best for 'today' or 'lately'): "
                 + "a map of the newest chats (id | date | title). With 'query': the best matching messages (id | date | role | snippet). "
                 + "Use 1-3 plain keywords; retry with a synonym if nothing is found.",
                 ["query": ToolArgs.prop("string", "Keywords to find in message text. Omit for the map."),
                  "limit": ToolArgs.prop("integer", "Max lines (map up to 40, matches up to 20).")], []),
            spec("read", "Read the latest messages of one saved chat. 'chat_id' is the id (or its first 8 characters) from memory_search.",
                 ["chat_id": ToolArgs.prop("string", "Chat id or its first 8 characters."),
                  "limit": ToolArgs.prop("integer", "How many of the latest messages, 1-60. Default 20."),
                  "include_context": ToolArgs.prop("boolean", "Also return how automation answers were produced. Default false.")],
                 ["chat_id"])
        ]
    }
}
