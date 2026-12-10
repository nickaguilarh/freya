import Foundation
import Observation

/// Use case: keeps the chat transcript in a `ChatHistoryStore` and lets the user come back to it.
///
/// The conversation record is created lazily, on the first committed message, so opening the chat
/// and closing it again leaves nothing behind. Writes run one after another in commit order.
@Observable
@MainActor
final class ChatHistorySession {
    static let maxTitleLength = 60

    /// Newest first.
    private(set) var conversations: [ConversationRecord] = []
    /// `nil` is a fresh chat that has no record yet.
    private(set) var currentID: UUID?
    /// Last store failure, `nil` when fine.
    private(set) var errorMessage: String?

    @ObservationIgnored private let store: any ChatHistoryStore
    @ObservationIgnored private let chat: ChatSession
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let makeID: () -> UUID
    @ObservationIgnored private var pending: Task<Void, Never>?
    /// Message timestamps strictly increase so stores that sort by `createdAt` keep the order.
    @ObservationIgnored private var lastStamp = Date.distantPast

    init(
        store: any ChatHistoryStore,
        chat: ChatSession,
        now: @escaping () -> Date = Date.init,
        makeID: @escaping () -> UUID = UUID.init
    ) {
        self.store = store
        self.chat = chat
        self.now = now
        self.makeID = makeID
        chat.onMessageCommitted = { [weak self] message in self?.commit(message) }
    }

    func reload() async {
        await waitForPendingWrites()
        do {
            conversations = try await store.conversations()
            errorMessage = nil
        } catch {
            errorMessage = Self.describe(error)
        }
    }

    /// Drops the transcript and starts a chat that is not saved until its first message.
    func startNew() {
        chat.reset()
        currentID = nil
    }

    func open(id: UUID) async {
        await waitForPendingWrites()
        do {
            let saved = try await store.messages(conversationID: id)
            chat.restore(saved.compactMap(Self.chatMessage))
            currentID = id
            errorMessage = nil
        } catch {
            errorMessage = Self.describe(error)
        }
    }

    func delete(id: UUID) async {
        if currentID == id { startNew() }
        conversations.removeAll { $0.id == id }
        await run { [store] in try await store.deleteConversation(id: id) }
    }

    func rename(id: UUID, title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[index].title = trimmed
        let record = conversations[index]
        await run { [store] in try await store.save(record) }
    }

    /// Reads the saved transcript without opening it.
    func messages(for id: UUID) async -> [ChatMessage] {
        await waitForPendingWrites()
        do {
            return try await store.messages(conversationID: id).compactMap(Self.chatMessage)
        } catch {
            errorMessage = Self.describe(error)
            return []
        }
    }

    /// Resolves once every write queued so far has finished.
    func waitForPendingWrites() async {
        await pending?.value
    }

    // MARK: - Writing

    private func commit(_ message: ChatMessage) {
        let stamp = max(now(), lastStamp.addingTimeInterval(0.001))
        lastStamp = stamp

        let row: StoredMessage
        var record: ConversationRecord?
        if let id = currentID {
            row = Self.stored(message, id: makeID(), in: id, at: stamp)
            record = conversations.first { $0.id == id }
            record?.updatedAt = stamp
        } else {
            let id = makeID()
            currentID = id
            row = Self.stored(message, id: makeID(), in: id, at: stamp)
            record = ConversationRecord(
                id: id,
                title: String(message.text.prefix(Self.maxTitleLength)),
                createdAt: stamp,
                updatedAt: stamp
            )
        }
        if let record {
            conversations.removeAll { $0.id == record.id }
            conversations.insert(record, at: 0)
            conversations.sort { $0.updatedAt > $1.updatedAt }
        }
        let saved = record
        enqueue { [store] in
            if let saved { try await store.save(saved) }
            try await store.save(row)
        }
    }

    /// Runs `operation` after everything queued before it.
    private func enqueue(_ operation: @escaping @MainActor () async throws -> Void) {
        let previous = pending
        pending = Task { [weak self] in
            await previous?.value
            do {
                try await operation()
            } catch {
                self?.errorMessage = Self.describe(error)
            }
        }
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) async {
        enqueue(operation)
        await waitForPendingWrites()
    }

    // MARK: - Mapping

    private static func stored(_ message: ChatMessage, id: UUID, in conversationID: UUID, at date: Date) -> StoredMessage {
        StoredMessage(id: id, conversationID: conversationID, role: role(message.role), text: message.text, createdAt: date,
                      context: message.context)
    }

    private static func role(_ role: ChatMessage.Role) -> String {
        switch role {
        case .user: "user"
        case .assistant: "assistant"
        case .error: "error"
        }
    }

    private static func chatMessage(_ stored: StoredMessage) -> ChatMessage? {
        let role: ChatMessage.Role
        switch stored.role {
        case "user": role = .user
        case "assistant": role = .assistant
        case "error": role = .error
        default: return nil
        }
        return ChatMessage(role: role, text: stored.text, context: stored.context)
    }

    private static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? "Couldn't reach the chat history."
    }
}

/// Plain-text export of one conversation (Markdown), including how each answer was produced when it is saved.
enum ChatExport {
    static func markdown(title: String, messages: [ChatMessage]) -> String {
        var parts = ["# \(title)"]
        for message in messages {
            let who: String
            switch message.role {
            case .user: who = "User"
            case .assistant: who = "Assistant"
            case .error: who = "Error"
            }
            var block = "## \(who)\n\n\(message.text)"
            if let context = message.context, !context.isEmpty {
                block += "\n\n<details><summary>How it was produced</summary>\n\n```\n\(context)\n```\n\n</details>"
            }
            parts.append(block)
        }
        return parts.joined(separator: "\n\n") + "\n"
    }
}
