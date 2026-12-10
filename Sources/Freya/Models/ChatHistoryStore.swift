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

/// In-memory history for tests and `--debug-*` runs.
final class InMemoryChatHistoryStore: ChatHistoryStore, @unchecked Sendable {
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
}
