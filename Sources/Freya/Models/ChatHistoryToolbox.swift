import Foundation

/// Read-only tools that let the assistant consult the saved chats ("what did we decide about the daily last
/// week?", "find what I asked about OVH"). It reads through the `ChatHistoryStore` port, so it works with the
/// in-memory fake in tests and `--debug-*` runs. It never changes or deletes anything.
@MainActor
final class ChatHistoryToolbox: AIToolProvider {
    static let prefix = "chat_history_"
    let id = "chat_history"
    let title = "Chat history"

    let tools: [AIToolSpec]
    private let store: any ChatHistoryStore
    private let isEnabled: () -> Bool

    /// How many of the newest conversations a search reads.
    static let searchScope = 100

    init(store: any ChatHistoryStore, isEnabled: @escaping () -> Bool = { true }) {
        self.store = store
        self.isEnabled = isEnabled
        self.tools = Self.specs()
    }

    func call(name: String, argumentsJSON: String) async -> AIToolResult {
        guard name.hasPrefix(Self.prefix), tools.contains(where: { $0.name == name }) else {
            return .failure("Unknown tool '\(name)'. Available tools: \(tools.map(\.name).joined(separator: ", ")).")
        }
        guard isEnabled() else { return .failure("Chat history access is turned off in Freya's settings.") }
        do {
            let args = try ToolArgs(json: argumentsJSON)
            switch String(name.dropFirst(Self.prefix.count)) {
            case "list": return try await list(args)
            case "search": return try await search(args)
            case "read": return try await read(args)
            default: return .failure("Unknown tool '\(name)'.")
            }
        } catch let error as ToolArgError {
            return .failure(error.message)
        } catch {
            return .failure("Could not read the chat history: \(error.localizedDescription)")
        }
    }

    // MARK: - Use cases

    private func list(_ args: ToolArgs) async throws -> AIToolResult {
        let limit = min(max(try args.optionalInt("limit") ?? 20, 1), 50)
        let query = try args.optionalString("query")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var items = try await store.conversations()
        if !query.isEmpty { items = items.filter { $0.title.localizedCaseInsensitiveContains(query) } }
        let result = items.prefix(limit).map { ["id": $0.id.uuidString, "title": $0.title, "updated_at": ToolArgs.iso($0.updatedAt)] }
        return .ok(try ToolArgs.encode(["conversations": result, "total_matching": items.count]))
    }

    private func search(_ args: ToolArgs) async throws -> AIToolResult {
        let query = try args.string("query", trimmed: true, nonEmpty: true)
        let limit = min(max(try args.optionalInt("limit") ?? 10, 1), 30)
        var hits: [[String: Any]] = []
        for conversation in try await store.conversations().prefix(Self.searchScope) {
            for message in try await store.messages(conversationID: conversation.id)
            where message.role != "error" && message.text.localizedCaseInsensitiveContains(query) {
                hits.append(["conversation_id": conversation.id.uuidString, "title": conversation.title, "role": message.role,
                             "at": ToolArgs.iso(message.createdAt), "snippet": Self.snippet(of: message.text, around: query)])
                if hits.count >= limit { return .ok(try ToolArgs.encode(["matches": hits, "truncated": true])) }
            }
        }
        return .ok(try ToolArgs.encode(["matches": hits, "truncated": false]))
    }

    private func read(_ args: ToolArgs) async throws -> AIToolResult {
        let id = try args.uuid("conversation_id")
        guard let conversation = try await store.conversations().first(where: { $0.id == id }) else {
            throw ToolArgError("No conversation with id \(id.uuidString). Use chat_history_list or chat_history_search to find ids.")
        }
        let limit = min(max(try args.optionalInt("limit") ?? 40, 1), 100)
        let withContext = try args.optionalBool("include_context") ?? false
        let messages = try await store.messages(conversationID: id).filter { $0.role != "error" }
        let shown = messages.suffix(limit).map { message -> [String: Any] in
            var item: [String: Any] = ["role": message.role, "at": ToolArgs.iso(message.createdAt),
                                       "text": String(message.text.prefix(1500))]
            if withContext, let context = message.context, !context.isEmpty { item["context"] = String(context.prefix(3000)) }
            else if message.context?.isEmpty == false { item["has_context"] = true }
            return item
        }
        return .ok(try ToolArgs.encode(["id": id.uuidString, "title": conversation.title, "messages_total": messages.count,
                                        "messages": shown]))
    }

    // MARK: - Helpers

    /// About 160 characters of `text` around the first match, on one line.
    static func snippet(of text: String, around query: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        guard let range = flat.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) ?? flat.range(of: query, options: .caseInsensitive) else {
            return String(flat.prefix(160))
        }
        let start = flat.index(range.lowerBound, offsetBy: -60, limitedBy: flat.startIndex) ?? flat.startIndex
        let end = flat.index(range.upperBound, offsetBy: 100, limitedBy: flat.endIndex) ?? flat.endIndex
        return (start > flat.startIndex ? "…" : "") + flat[start..<end] + (end < flat.endIndex ? "…" : "")
    }

    private static func specs() -> [AIToolSpec] {
        func spec(_ name: String, _ text: String, _ props: [String: [String: Any]], _ required: [String]) -> AIToolSpec {
            ToolArgs.spec(prefix + name, text, props, required, readOnly: true)
        }
        return [
            spec("list", "List saved chats (newest first) with id, title and last update. 'query' filters by title.",
                 ["query": ToolArgs.prop("string", "Optional text the title must contain."),
                  "limit": ToolArgs.prop("integer", "How many to return, 1-50. Default 20.")], []),
            spec("search", "Search the text of the user's saved chat messages (their questions and the answers) for a word or phrase. "
                 + "Returns short snippets with the chat id; use chat_history_read for more.",
                 ["query": ToolArgs.prop("string", "Word or phrase to look for."),
                  "limit": ToolArgs.prop("integer", "Max matches, 1-30. Default 10.")], ["query"]),
            spec("read", "Read the messages of one saved chat (the last N, oldest first). Automation answers have has_context = true; "
                 + "set include_context to also get how they were produced.",
                 ["conversation_id": ToolArgs.prop("string", "Chat id (UUID) from chat_history_list or chat_history_search."),
                  "limit": ToolArgs.prop("integer", "How many of the latest messages, 1-100. Default 40."),
                  "include_context": ToolArgs.prop("boolean", "Include the hidden run context of automation answers. Default false.")],
                 ["conversation_id"])
        ]
    }
}
