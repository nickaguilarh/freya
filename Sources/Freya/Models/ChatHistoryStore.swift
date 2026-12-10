import Foundation

/// A saved conversation. The title is the first user message, shortened, unless renamed.
struct ConversationRecord: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var title: String
    var createdAt: Date
    var updatedAt: Date
}

/// One saved message. `role` is `"user"`, `"assistant"` or `"error"`.
struct StoredMessage: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var conversationID: UUID
    var role: String
    var text: String
    var createdAt: Date
    /// Hidden context sent to the model with this message (see `ChatMessage.context`).
    var context: String?

    init(id: UUID, conversationID: UUID, role: String, text: String, createdAt: Date, context: String? = nil) {
        self.id = id
        self.conversationID = conversationID
        self.role = role
        self.text = text
        self.createdAt = createdAt
        self.context = context
    }
}

/// Port: persistence of chat history. Separate from `WorkStore` and `BoardStore`.
protocol ChatHistoryStore: AnyObject, Sendable {
    /// Newest `updatedAt` first.
    func conversations() async throws -> [ConversationRecord]
    func save(_ conversation: ConversationRecord) async throws
    /// Also deletes its messages.
    func deleteConversation(id: UUID) async throws

    /// Oldest first.
    func messages(conversationID: UUID) async throws -> [StoredMessage]
    func save(_ message: StoredMessage) async throws
}

/// One saved message found by a search.
struct ChatSearchHit: Equatable, Sendable {
    var conversationID: UUID
    var title: String
    var role: String
    var at: Date
    var snippet: String
}

/// Port: full-text search over the saved messages ("what did I say about OVH?"). A separate port from
/// `ChatHistoryStore` so the history screen does not depend on a capability only the AI memory needs.
protocol ChatSearchStore: AnyObject, Sendable {
    /// Best matches first, never `error` messages. Words are matched as prefixes, accents and case ignored.
    func searchMessages(query: String, limit: Int) async throws -> [ChatSearchHit]
}

enum ChatSearchQuery {
    /// Lowercase words of 2+ letters or digits, without duplicates, at most 8.
    static func terms(_ query: String) -> [String] {
        var seen = Set<String>()
        let words = query.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .map { String($0).lowercased() }
            .filter { $0.count >= 2 && seen.insert($0).inserted }
        return Array(words.prefix(8))
    }
}

/// In-memory history for tests and `--debug-*` runs.
final class InMemoryChatHistoryStore: ChatHistoryStore, ChatSearchStore, @unchecked Sendable {
    private let lock = NSLock()
    private var records: [UUID: ConversationRecord] = [:]
    private var stored: [UUID: StoredMessage] = [:]

    init() {}

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func conversations() async throws -> [ConversationRecord] {
        locked { records.values.sorted { ($0.updatedAt, $0.id.uuidString) > ($1.updatedAt, $1.id.uuidString) } }
    }

    func save(_ conversation: ConversationRecord) async throws { locked { records[conversation.id] = conversation } }

    func deleteConversation(id: UUID) async throws {
        locked {
            records[id] = nil
            stored = stored.filter { $0.value.conversationID != id }
        }
    }

    func messages(conversationID: UUID) async throws -> [StoredMessage] {
        locked {
            stored.values.filter { $0.conversationID == conversationID }
                .sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
        }
    }

    func save(_ message: StoredMessage) async throws { locked { stored[message.id] = message } }

    /// Same contract as the SQL adapter: prefix match on any word, more distinct words first, then newest.
    func searchMessages(query: String, limit: Int) async throws -> [ChatSearchHit] {
        let terms = ChatSearchQuery.terms(query)
        guard !terms.isEmpty else { return [] }
        return locked {
            let scored: [(message: StoredMessage, score: Int)] = stored.values.compactMap { message in
                guard message.role != "error" else { return nil }
                let words = Self.allWords(message.text)
                let score = terms.filter { term in words.contains { $0.hasPrefix(term) } }.count
                return score > 0 ? (message, score) : nil
            }
            return scored.sorted { ($0.score, $0.message.createdAt, $0.message.id.uuidString) > ($1.score, $1.message.createdAt, $1.message.id.uuidString) }
                .prefix(max(limit, 0)).map { item in
                    ChatSearchHit(conversationID: item.message.conversationID, title: records[item.message.conversationID]?.title ?? "",
                                  role: item.message.role, at: item.message.createdAt, snippet: String(item.message.text.prefix(160)))
                }
        }
    }

    private static func allWords(_ text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }.map { String($0).lowercased() }
    }
}
