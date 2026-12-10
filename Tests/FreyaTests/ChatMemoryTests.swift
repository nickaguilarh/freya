import Libsql
import XCTest

/// The assistant's chat memory: FTS5 search in the libSQL file (schema v10), the in-memory fake with the same
/// contract, and the two read-only tools. No network.
final class LibsqlChatSearchTests: XCTestCase {
    private var directory: URL!
    private var path: URL { directory.appendingPathComponent("freya.db") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("freya-search-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    private func chat(_ title: String, at seconds: TimeInterval = 0) -> ConversationRecord {
        let date = Date(timeIntervalSince1970: 1_700_000_000 + seconds)
        return ConversationRecord(id: UUID(), title: title, createdAt: date, updatedAt: date)
    }

    private func message(_ text: String, in chat: ConversationRecord, role: String = "user", at seconds: TimeInterval = 0) -> StoredMessage {
        StoredMessage(id: UUID(), conversationID: chat.id, role: role, text: text,
                      createdAt: Date(timeIntervalSince1970: 1_700_000_000 + seconds))
    }

    func testFTS5IsAvailableAndSearchFindsPrefixesIgnoringAccentsAndCase() async throws {
        let store = LibsqlWorkStore(path: path)
        let conversation = chat("OVH billing")
        try await store.save(conversation)
        try await store.save(message("Revisé la FACTURACIÓN de OVH y los créditos", in: conversation))
        try await store.save(message("Algo sin relación alguna", in: conversation, at: 1))

        let byAccentless = try await store.searchMessages(query: "facturacion", limit: 5)
        XCTAssertEqual(byAccentless.count, 1)
        XCTAssertEqual(byAccentless.first?.title, "OVH billing")
        XCTAssertTrue(byAccentless.first?.snippet.localizedCaseInsensitiveContains("facturaci") == true)
        let byPrefix = try await store.searchMessages(query: "credi", limit: 5)
        XCTAssertEqual(byPrefix.count, 1)
        let none = try await store.searchMessages(query: "kubernetes", limit: 5)
        XCTAssertTrue(none.isEmpty)
    }

    func testErrorMessagesAndEmptyQueriesNeverMatch() async throws {
        let store = LibsqlWorkStore(path: path)
        let conversation = chat("c")
        try await store.save(conversation)
        try await store.save(message("secret failure text", in: conversation, role: "error"))
        let hits = try await store.searchMessages(query: "failure", limit: 5)
        XCTAssertTrue(hits.isEmpty)
        let blank = try await store.searchMessages(query: "  ! ", limit: 5)
        XCTAssertTrue(blank.isEmpty)
    }

    func testTheIndexFollowsEditsAndDeletes() async throws {
        let store = LibsqlWorkStore(path: path)
        let conversation = chat("c")
        try await store.save(conversation)
        var item = message("original sentinel", in: conversation)
        try await store.save(item)
        let before = try await store.searchMessages(query: "sentinel", limit: 5)
        XCTAssertEqual(before.count, 1)

        item.text = "rewritten beacon"
        try await store.save(item)
        let oldWord = try await store.searchMessages(query: "sentinel", limit: 5)
        XCTAssertTrue(oldWord.isEmpty)
        let newWord = try await store.searchMessages(query: "beacon", limit: 5)
        XCTAssertEqual(newWord.count, 1)

        try await store.deleteConversation(id: conversation.id)
        let gone = try await store.searchMessages(query: "beacon", limit: 5)
        XCTAssertTrue(gone.isEmpty)
    }

    func testMoreMatchedWordsRankFirstAndLimitApplies() async throws {
        let store = LibsqlWorkStore(path: path)
        let conversation = chat("c")
        try await store.save(conversation)
        let weak = message("proveedor de internet", in: conversation, at: 1)
        let strong = message("problema con el proveedor de hosting y la factura", in: conversation, at: 2)
        try await store.save(weak)
        try await store.save(strong)
        let hits = try await store.searchMessages(query: "proveedor factura", limit: 5)
        XCTAssertEqual(hits.count, 2)
        XCTAssertTrue(hits.first?.snippet.contains("factura") == true)
        let one = try await store.searchMessages(query: "proveedor factura", limit: 1)
        XCTAssertEqual(one.count, 1)
    }

    func testMigrationFromV9IndexesTheMessagesThatAlreadyExist() async throws {
        let conversation = chat("old chat")
        do {
            let connection = try Database(path.path).connect()
            for sql in [LibsqlSchema.v1, LibsqlSchema.v2, LibsqlSchema.v3, LibsqlSchema.v4, LibsqlSchema.v5,
                        LibsqlSchema.v6, LibsqlSchema.v7, LibsqlSchema.v8, LibsqlSchema.v9] {
                try connection.executeBatch(sql)
            }
            _ = try connection.execute("INSERT INTO conversations (id, title, created_at, updated_at) VALUES (?, ?, ?, ?)",
                                       [conversation.id.uuidString, conversation.title, "2023-11-14T22:13:20.000Z", "2023-11-14T22:13:20.000Z"])
            _ = try connection.execute("INSERT INTO chat_messages (id, conversation_id, role, body, created_at) VALUES (?, ?, 'user', ?, ?)",
                                       [UUID().uuidString, conversation.id.uuidString, "legacy marker text", "2023-11-14T22:13:20.000Z"])
            _ = try connection.execute("PRAGMA user_version = 9")
        }
        let store = LibsqlWorkStore(path: path)
        let hits = try await store.searchMessages(query: "marker", limit: 5)
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.title, "old chat")
    }
}

@MainActor
final class ChatMemoryToolboxTests: XCTestCase {
    private let store = InMemoryChatHistoryStore()
    private var enabled = true
    private lazy var toolbox = ChatHistoryToolbox(history: store, search: store, isEnabled: { [unowned self] in enabled })

    private func seed() async throws -> (ConversationRecord, ConversationRecord) {
        let older = ConversationRecord(id: UUID(), title: "OVH billing", createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                                       updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let newer = ConversationRecord(id: UUID(), title: "Daily draft", createdAt: Date(timeIntervalSince1970: 1_700_100_000),
                                       updatedAt: Date(timeIntervalSince1970: 1_700_100_000))
        try await store.save(older)
        try await store.save(newer)
        try await store.save(StoredMessage(id: UUID(), conversationID: older.id, role: "user", text: "Revisé la facturación de OVH",
                                           createdAt: Date(timeIntervalSince1970: 1_700_000_100)))
        try await store.save(StoredMessage(id: UUID(), conversationID: older.id, role: "error", text: "facturación falló",
                                           createdAt: Date(timeIntervalSince1970: 1_700_000_200)))
        try await store.save(StoredMessage(id: UUID(), conversationID: newer.id, role: "assistant", text: "Draft ready",
                                           createdAt: Date(timeIntervalSince1970: 1_700_100_100), context: "## Tool calls (1)\n1. slack"))
        return (older, newer)
    }

    func testTheMapListsNewestChatsFirstAsShortLines() async throws {
        let (older, newer) = try await seed()
        let result = await toolbox.call(name: "memory_search", argumentsJSON: "{}")
        XCTAssertFalse(result.isError)
        let newerLine = String(newer.id.uuidString.lowercased().prefix(8))
        let olderLine = String(older.id.uuidString.lowercased().prefix(8))
        let newerAt = try XCTUnwrap(result.text.range(of: newerLine)).lowerBound
        let olderAt = try XCTUnwrap(result.text.range(of: olderLine)).lowerBound
        XCTAssertLessThan(newerAt, olderAt)
        XCTAssertTrue(result.text.contains("Daily draft"))
    }

    func testSearchReturnsSnippetsAndSkipsErrorMessages() async throws {
        _ = try await seed()
        let result = await toolbox.call(name: "memory_search", argumentsJSON: #"{"query":"facturacion"}"#)
        XCTAssertFalse(result.isError)
        XCTAssertTrue(result.text.contains("Revisé la facturación de OVH"))
        XCTAssertFalse(result.text.contains("falló"))
        let none = await toolbox.call(name: "memory_search", argumentsJSON: #"{"query":"kubernetes"}"#)
        XCTAssertTrue(none.text.contains("Nothing found"))
        let bad = await toolbox.call(name: "memory_search", argumentsJSON: #"{"query":"!"}"#)
        XCTAssertTrue(bad.isError)
    }

    func testReadAcceptsAShortIdAndHidesRunContextUnlessAsked() async throws {
        let (_, newer) = try await seed()
        let short = String(newer.id.uuidString.prefix(8))
        let plain = await toolbox.call(name: "memory_read", argumentsJSON: #"{"chat_id":"\#(short)"}"#)
        XCTAssertFalse(plain.isError)
        XCTAssertTrue(plain.text.contains("Draft ready"))
        XCTAssertTrue(plain.text.contains("has run context"))
        XCTAssertFalse(plain.text.contains("Tool calls"))
        let full = await toolbox.call(name: "memory_read", argumentsJSON: #"{"chat_id":"\#(short)","include_context":true}"#)
        XCTAssertTrue(full.text.contains("Tool calls"))
        let missing = await toolbox.call(name: "memory_read", argumentsJSON: #"{"chat_id":"ffffffff"}"#)
        XCTAssertTrue(missing.isError)
    }

    func testItIsReadOnlyAndCanBeTurnedOff() async throws {
        _ = try await seed()
        XCTAssertTrue(toolbox.tools.allSatisfy(\.readOnly))
        XCTAssertEqual(toolbox.tools.map(\.name), ["memory_search", "memory_read"])
        enabled = false
        let off = await toolbox.call(name: "memory_search", argumentsJSON: "{}")
        XCTAssertTrue(off.isError)
        XCTAssertTrue(off.text.contains("turned off"))
    }

    func testTheInMemoryFakeFollowsTheSameContract() async throws {
        _ = try await seed()
        let hits = try await store.searchMessages(query: "FACTURACION ovh", limit: 5)
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.title, "OVH billing")
        XCTAssertEqual(ChatSearchQuery.terms("¿Qué  hice, ayer? ayer"), ["que", "hice", "ayer"])
    }
}

@MainActor
final class ChatToolContextTests: XCTestCase {
    private final class ToolUsingAssistant: AssistantPort {
        func reply(to history: [ChatMessage]) -> AsyncThrowingStream<String, Error> {
            AsyncThrowingStream { $0.yield("done"); $0.finish() }
        }
        func takeToolContext() -> String? {
            AutomationRunTrace.toolCallsContext([.init(name: "memory_search", argumentsJSON: #"{"query":"daily"}"#, result: "hit",
                                                       isError: false, blocked: false)])
        }
    }

    func testAReplyThatUsedToolsKeepsTheCallsAsContext() async {
        let session = ChatSession(assistant: ToolUsingAssistant())
        var committed: [ChatMessage] = []
        session.onMessageCommitted = { committed.append($0) }
        await session.send("hi")
        let reply = committed.last { $0.role == .assistant }
        XCTAssertTrue(reply?.context?.contains("## Tool calls (1)") == true)
        XCTAssertTrue(reply?.context?.contains("memory_search") == true)
        XCTAssertNil(AutomationRunTrace.toolCallsContext([]))
    }
}

final class ChatExportTests: XCTestCase {
    func testMarkdownHasEveryMessageAndTheRunContext() {
        let text = ChatExport.markdown(title: "Daily", messages: [
            ChatMessage(role: .user, text: "hola"),
            ChatMessage(role: .assistant, text: "listo", context: "## Tool calls (1)")
        ])
        XCTAssertTrue(text.hasPrefix("# Daily"))
        XCTAssertTrue(text.contains("## User\n\nhola"))
        XCTAssertTrue(text.contains("## Assistant\n\nlisto"))
        XCTAssertTrue(text.contains("## Tool calls (1)"))
    }
}

@MainActor
final class ChatMemoryCurrentChatTests: XCTestCase {
    func testTheChatInProgressNeverAnswersItself() async throws {
        let store = InMemoryChatHistoryStore()
        let now = Date()
        let current = ConversationRecord(id: UUID(), title: "De qué hablamos hoy", createdAt: now, updatedAt: now)
        let other = ConversationRecord(id: UUID(), title: "Reporte", createdAt: now.addingTimeInterval(-60), updatedAt: now.addingTimeInterval(-60))
        try await store.save(current)
        try await store.save(other)
        try await store.save(StoredMessage(id: UUID(), conversationID: current.id, role: "user", text: "hablamos hoy", createdAt: now))
        try await store.save(StoredMessage(id: UUID(), conversationID: other.id, role: "assistant", text: "hoy trabajé en OVH",
                                           createdAt: now.addingTimeInterval(-60)))
        let toolbox = ChatHistoryToolbox(history: store, search: store, currentChat: { current.id })

        let search = await toolbox.call(name: "memory_search", argumentsJSON: #"{"query":"hoy"}"#)
        XCTAssertTrue(search.text.contains("OVH"))
        XCTAssertFalse(search.text.contains("hablamos hoy"))
        let map = await toolbox.call(name: "memory_search", argumentsJSON: "{}")
        XCTAssertTrue(map.text.contains("Reporte"))
        XCTAssertFalse(map.text.contains("De qué hablamos hoy"))
    }
}

final class ToolsRejectedContextTests: XCTestCase {
    func testARejectedToolRequestLeavesTheReasonInTheContext() throws {
        let context = try XCTUnwrap(AutomationRunTrace.toolCallsContext([], note: "The server refused the request with 40 tools (HTTP 400: too many)."))
        XCTAssertTrue(context.contains("## Notes"))
        XCTAssertTrue(context.contains("HTTP 400: too many"))
        XCTAssertNil(AutomationRunTrace.toolCallsContext([], note: nil))
    }
}

@MainActor
final class NextChecklistItemTests: XCTestCase {
    func testTheCardShowsTheFirstItemNotDoneAndAdvancesWhenTicked() async throws {
        let session = BoardSession(store: InMemoryBoardStore(), checklist: InMemoryChecklistStore())
        await session.load()
        await session.addCard(title: "Trazabilidad", to: try XCTUnwrap(session.columns.first?.id))
        let card = try XCTUnwrap(session.cards.first { $0.title == "Trazabilidad" })
        await session.addChecklistItem(text: "uno", to: card.id)
        await session.addChecklistItem(text: "dos", to: card.id)
        XCTAssertEqual(session.nextChecklistItem(of: card.id)?.text, "uno")

        await session.toggleChecklistItem(id: try XCTUnwrap(session.nextChecklistItem(of: card.id)).id)
        XCTAssertEqual(session.nextChecklistItem(of: card.id)?.text, "dos")
        await session.toggleChecklistItem(id: try XCTUnwrap(session.nextChecklistItem(of: card.id)).id)
        XCTAssertNil(session.nextChecklistItem(of: card.id))
    }
}
