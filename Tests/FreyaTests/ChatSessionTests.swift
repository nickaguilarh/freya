import XCTest

@MainActor
private final class FakeAssistant: AssistantPort {
    struct Failure: Error {}

    /// Chunks to yield, then an optional error.
    var chunks: [String] = ["reply"]
    var failure: Error?
    private(set) var receivedHistory: [ChatMessage] = []
    var onReply: (() -> Void)?

    func reply(to history: [ChatMessage]) -> AsyncThrowingStream<String, Error> {
        receivedHistory = history
        onReply?()
        let chunks = chunks, failure = failure
        return AsyncThrowingStream { continuation in
            for chunk in chunks { continuation.yield(chunk) }
            continuation.finish(throwing: failure)
        }
    }
}

@MainActor
final class ChatSessionTests: XCTestCase {
    private var assistant: FakeAssistant!
    private var session: ChatSession!

    override func setUp() {
        assistant = FakeAssistant()
        session = ChatSession(assistant: assistant, flushInterval: .zero)
    }

    func testSendAppendsPromptAndReply() async {
        assistant.chunks = ["hello ", "there"]
        await session.send("hi")
        XCTAssertEqual(session.messages.map(\.role), [.user, .assistant])
        XCTAssertEqual(session.messages.map(\.text), ["hi", "hello there"])
        XCTAssertEqual(session.status, .idle)
    }

    func testOnReplyFinishedReceivesTheFullReply() async {
        assistant.chunks = ["hello ", "there"]
        var finished: [String] = []
        session.onReplyFinished = { finished.append($0) }
        await session.send("hi")
        XCTAssertEqual(finished, ["hello there"])
    }

    func testDotIsGrayUntilAReplyArrivesThenOrangeUntilSeen() async {
        XCTAssertEqual(session.dotState, .inactive)
        await session.send("hi")
        XCTAssertEqual(session.dotState, .attention, "an unread reply needs attention")
        session.markSeen()
        XCTAssertEqual(session.dotState, .inactive)
    }

    func testDotIsGreenWhileWorking() async {
        var seen: DotState?
        assistant.onReply = { [unowned session] in seen = session?.dotState }
        await session.send("hi")
        XCTAssertEqual(seen, .working)
    }

    func testDotNeedsAttentionAfterAnError() async {
        assistant.failure = FakeAssistant.Failure()
        await session.send("hi")
        XCTAssertEqual(session.dotState, .attention)
    }

    func testStreamedChunksGrowOneMessage() async {
        assistant.chunks = ["a", "b", "c"]
        await session.send("hi")
        XCTAssertEqual(session.messages.count, 2, "chunks must not create one message each")
        XCTAssertEqual(session.messages.last?.text, "abc")
    }

    func testStatusIsThinkingWhileWaiting() async {
        var seen: AssistantStatus?
        assistant.onReply = { [unowned session] in seen = session?.status }
        await session.send("hi")
        XCTAssertEqual(seen, .thinking)
    }

    func testAssistantReceivesTheWholeConversationIncludingThePrompt() async {
        await session.send("one")
        await session.send("two")
        XCTAssertEqual(assistant.receivedHistory.map(\.text), ["one", "reply", "two"])
    }

    func testBlankInputIsIgnored() async {
        await session.send("   \n ")
        XCTAssertTrue(session.messages.isEmpty)
        XCTAssertEqual(session.status, .idle)
    }

    func testPromptIsTrimmed() async {
        await session.send("  hi  ")
        XCTAssertEqual(session.messages.first?.text, "hi")
    }

    func testFailureShowsTheErrorsOwnWords() async {
        assistant.chunks = []
        assistant.failure = AssistantError.missingToken
        await session.send("hi")
        XCTAssertEqual(session.status, .error)
        XCTAssertEqual(session.messages.last?.role, .error)
        XCTAssertEqual(session.messages.last?.text, AssistantError.missingToken.errorDescription)
    }

    func testPartialReplyIsKeptWhenTheStreamFails() async {
        assistant.chunks = ["partial"]
        assistant.failure = AssistantError.network("lost")
        await session.send("hi")
        XCTAssertEqual(session.messages.map(\.role), [.user, .assistant, .error])
        XCTAssertEqual(session.messages[1].text, "partial")
    }

    func testEmptyReplyIsAnError() async {
        assistant.chunks = []
        await session.send("hi")
        XCTAssertEqual(session.status, .error)
        XCTAssertEqual(session.messages.last?.text, AssistantError.emptyReply.errorDescription)
    }

    func testCanSendAgainAfterAnError() async {
        assistant.chunks = []
        assistant.failure = FakeAssistant.Failure()
        await session.send("one")
        assistant.chunks = ["ok"]
        assistant.failure = nil
        await session.send("two")
        XCTAssertEqual(session.status, .idle)
        XCTAssertEqual(session.messages.last?.text, "ok")
    }

    func testUIUpdatesAreCoalesced() async {
        // With a long flush interval only the first chunk and the final flush reach the message.
        let slow = ChatSession(assistant: assistant, flushInterval: .seconds(60))
        assistant.chunks = Array(repeating: "x", count: 50)
        await slow.send("hi")
        XCTAssertEqual(slow.messages.last?.text, String(repeating: "x", count: 50))
    }

    func testItIsWaitingForTheReplyUntilTheFirstTextArrives() async {
        var waitingWhileRequestIsOut: Bool?
        assistant.onReply = { [unowned session] in waitingWhileRequestIsOut = session?.isWaitingForReply }
        await session.send("hi")
        XCTAssertEqual(waitingWhileRequestIsOut, true)
        XCTAssertFalse(session.isWaitingForReply, "done: the reply is on screen")
    }

    func testItIsNotWaitingWhenIdle() {
        XCTAssertFalse(session.isWaitingForReply)
    }

    func testAnErrorStopsTheWait() async {
        assistant.chunks = []
        assistant.failure = AssistantError.network("lost")
        await session.send("hi")
        XCTAssertFalse(session.isWaitingForReply)
    }
}
