import XCTest

@MainActor
private final class ScriptedAssistant: AssistantPort {
    var chunks: [String] = ["reply"]
    var onReply: (() -> Void)?
    /// Set when `holdOpen` is true so the test can feed the stream itself.
    var held: AsyncThrowingStream<String, Error>.Continuation?
    var holdOpen = false

    func reply(to history: [ChatMessage]) -> AsyncThrowingStream<String, Error> {
        onReply?()
        let chunks = chunks
        return AsyncThrowingStream { continuation in
            if holdOpen {
                held = continuation
            } else {
                for chunk in chunks { continuation.yield(chunk) }
                continuation.finish()
            }
        }
    }
}

private final class FlakyHistoryStore: ChatHistoryStore, @unchecked Sendable {
    struct Failure: LocalizedError { var errorDescription: String? { "disk full" } }

    let base = InMemoryChatHistoryStore()
    private let lock = NSLock()
    private var failing = false
    var isFailing: Bool {
        get { lock.withLock { failing } }
        set { lock.withLock { failing = newValue } }
    }

    private func check() throws { if isFailing { throw Failure() } }

    func conversations() async throws -> [ConversationRecord] { try check(); return try await base.conversations() }
    func save(_ conversation: ConversationRecord) async throws { try check(); try await base.save(conversation) }
    func deleteConversation(id: UUID) async throws { try check(); try await base.deleteConversation(id: id) }
    func messages(conversationID: UUID) async throws -> [StoredMessage] {
        try check()
        return try await base.messages(conversationID: conversationID)
    }
    func save(_ message: StoredMessage) async throws { try check(); try await base.save(message) }
}

@MainActor
final class ChatHistorySessionTests: XCTestCase {
    private var assistant: ScriptedAssistant!
    private var chat: ChatSession!
    private var store: FlakyHistoryStore!
    private var history: ChatHistorySession!
    private var clock = Date(timeIntervalSince1970: 1_000)

    override func setUp() {
        assistant = ScriptedAssistant()
        chat = ChatSession(assistant: assistant, flushInterval: .zero)
        store = FlakyHistoryStore()
        history = ChatHistorySession(store: store, chat: chat, now: { [unowned self] in
            clock.addTimeInterval(1)
            return clock
        })
    }

    func testNothingIsSavedUntilTheFirstMessage() async {
        await history.reload()
        XCTAssertTrue(history.conversations.isEmpty)
        XCTAssertNil(history.currentID)
        let saved = try? await store.conversations()
        XCTAssertEqual(saved, [])
    }

    func testFirstMessageCreatesTheConversationLazily() async throws {
        await chat.send("hello")
        await history.waitForPendingWrites()
        let id = try XCTUnwrap(history.currentID)
        let saved = try await store.conversations()
        XCTAssertEqual(saved.map(\.id), [id])
        XCTAssertEqual(history.conversations.map(\.id), [id])
    }

    func testTitleIsTheFirstUserMessageTruncatedTo60() async throws {
        let long = String(repeating: "a", count: 100)
        await chat.send(long)
        await history.waitForPendingWrites()
        XCTAssertEqual(history.conversations.first?.title, String(repeating: "a", count: 60))
        await chat.send("second message")
        XCTAssertEqual(history.conversations.count, 1)
        XCTAssertEqual(history.conversations.first?.title, String(repeating: "a", count: 60))
    }

    func testMessagesArePersistedInOrder() async throws {
        assistant.chunks = ["one ", "two"]
        await chat.send("hi")
        await chat.send("again")
        await history.waitForPendingWrites()
        let id = try XCTUnwrap(history.currentID)
        let saved = try await store.messages(conversationID: id)
        XCTAssertEqual(saved.map(\.role), ["user", "assistant", "user", "assistant"])
        XCTAssertEqual(saved.map(\.text), ["hi", "one two", "again", "one two"])
    }

    func testTheHiddenContextOfAnAutomationMessageSurvivesAReload() async throws {
        chat.appendAssistantMessage("Daily draft", context: "Called slack_read_channel -> ok")
        await history.waitForPendingWrites()
        let id = try XCTUnwrap(history.currentID)
        let saved = try await store.messages(conversationID: id)
        XCTAssertEqual(saved.first?.context, "Called slack_read_channel -> ok")
        let reopened = await history.messages(for: id)
        XCTAssertEqual(reopened.first?.context, "Called slack_read_channel -> ok")
    }

    func testErrorMessagesArePersisted() async throws {
        assistant.chunks = []
        await chat.send("hi")
        await history.waitForPendingWrites()
        let id = try XCTUnwrap(history.currentID)
        let saved = try await store.messages(conversationID: id)
        XCTAssertEqual(saved.map(\.role), ["user", "error"])
    }

    func testOpenRestoresTheTranscript() async throws {
        await chat.send("first chat")
        await history.waitForPendingWrites()
        let first = try XCTUnwrap(history.currentID)
        history.startNew()
        await chat.send("second chat")
        XCTAssertEqual(chat.messages.map(\.text), ["second chat", "reply"])

        await history.open(id: first)
        XCTAssertEqual(history.currentID, first)
        XCTAssertEqual(chat.messages.map(\.text), ["first chat", "reply"])
        XCTAssertEqual(chat.status, .idle)

        await chat.send("more")
        await history.waitForPendingWrites()
        let saved = try await store.messages(conversationID: first)
        XCTAssertEqual(saved.map(\.text), ["first chat", "reply", "more", "reply"])
        XCTAssertEqual(history.conversations.count, 2)
        XCTAssertEqual(history.conversations.first?.id, first, "the continued chat moves to the top")
    }

    func testMessagesForPreviewDoesNotOpen() async throws {
        await chat.send("hi")
        await history.waitForPendingWrites()
        let id = try XCTUnwrap(history.currentID)
        history.startNew()
        let preview = await history.messages(for: id)
        XCTAssertEqual(preview.map(\.text), ["hi", "reply"])
        XCTAssertNil(history.currentID)
        XCTAssertTrue(chat.messages.isEmpty)
    }

    func testStartNewClearsTheChatAndTheNextMessageMakesANewRecord() async throws {
        await chat.send("one")
        await history.waitForPendingWrites()
        let first = try XCTUnwrap(history.currentID)
        history.startNew()
        XCTAssertNil(history.currentID)
        XCTAssertTrue(chat.messages.isEmpty)
        await chat.send("two")
        await history.waitForPendingWrites()
        XCTAssertNotEqual(history.currentID, first)
        XCTAssertEqual(history.conversations.count, 2)
    }

    func testDeletingTheCurrentConversationStartsANewChat() async throws {
        await chat.send("hi")
        await history.waitForPendingWrites()
        let id = try XCTUnwrap(history.currentID)
        await history.delete(id: id)
        XCTAssertNil(history.currentID)
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertTrue(history.conversations.isEmpty)
        let saved = try await store.conversations()
        XCTAssertTrue(saved.isEmpty)
        let leftover = try await store.messages(conversationID: id)
        XCTAssertTrue(leftover.isEmpty)
    }

    func testDeletingAnotherConversationKeepsTheCurrentOne() async throws {
        await chat.send("old")
        await history.waitForPendingWrites()
        let old = try XCTUnwrap(history.currentID)
        history.startNew()
        await chat.send("current")
        await history.waitForPendingWrites()
        let current = try XCTUnwrap(history.currentID)
        await history.delete(id: old)
        XCTAssertEqual(history.currentID, current)
        XCTAssertEqual(chat.messages.count, 2)
        XCTAssertEqual(history.conversations.map(\.id), [current])
    }

    func testRenameUpdatesTheStoreAndTheList() async throws {
        await chat.send("hi")
        await history.waitForPendingWrites()
        let id = try XCTUnwrap(history.currentID)
        await history.rename(id: id, title: "  Plans  ")
        XCTAssertEqual(history.conversations.first?.title, "Plans")
        let saved = try await store.conversations()
        XCTAssertEqual(saved.first?.title, "Plans")
        await history.rename(id: id, title: "   ")
        XCTAssertEqual(history.conversations.first?.title, "Plans", "blank titles are ignored")
    }

    func testReloadReadsTheStoreNewestFirst() async throws {
        await chat.send("old")
        history.startNew()
        await chat.send("new")
        await history.waitForPendingWrites()

        let fresh = ChatHistorySession(store: store, chat: ChatSession(assistant: assistant))
        await fresh.reload()
        XCTAssertEqual(fresh.conversations.map(\.title), ["new", "old"])
    }

    func testStoreFailureSetsErrorMessage() async {
        store.isFailing = true
        await chat.send("hi")
        await history.waitForPendingWrites()
        XCTAssertEqual(history.errorMessage, "disk full")
        XCTAssertEqual(chat.messages.count, 2, "the chat keeps working when saving fails")

        await history.reload()
        XCTAssertEqual(history.errorMessage, "disk full")
        store.isFailing = false
        await history.reload()
        XCTAssertNil(history.errorMessage)
    }

    func testResetDuringAnInFlightReplyDropsTheReply() async throws {
        assistant.holdOpen = true
        let started = expectation(description: "reply requested")
        assistant.onReply = { started.fulfill() }
        let sending = Task { await chat.send("hi") }
        await fulfillment(of: [started], timeout: 5)

        let id = try XCTUnwrap(history.currentID)
        history.startNew()
        XCTAssertEqual(chat.status, .idle)
        XCTAssertTrue(chat.messages.isEmpty)

        assistant.held?.yield("late")
        assistant.held?.finish()
        await sending.value
        await history.waitForPendingWrites()

        XCTAssertTrue(chat.messages.isEmpty, "the late reply must not reach the new chat")
        XCTAssertEqual(chat.status, .idle)
        let saved = try await store.messages(conversationID: id)
        XCTAssertEqual(saved.map(\.role), ["user"], "only the prompt was committed")
        XCTAssertNil(history.currentID)
    }
}
