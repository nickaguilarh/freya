import XCTest

@MainActor
final class CardRewriterTests: XCTestCase {
    func testRewriteParsesJSONInsideCodeFence() async throws {
        let fake = InMemoryTextCompletion()
        fake.reply = "```json\n{\"title\": \" Reactivar backups \", \"notes\": \"Revisar DB\"}\n```"
        let result = try await CardRewriter(completion: fake).rewrite(title: "reactivar los backups", notes: "db")
        XCTAssertEqual(result, CardRewrite(title: "Reactivar backups", notes: "Revisar DB", items: []))
        XCTAssertTrue(fake.prompts[0].contains("reactivar los backups"))
    }

    func testEmptyInputThrowsWithoutCallingAssistant() async {
        let fake = InMemoryTextCompletion()
        do {
            _ = try await CardRewriter(completion: fake).rewrite(title: " ", notes: "")
            XCTFail("expected error")
        } catch { XCTAssertEqual(error as? CardRewriteError, .nothingToRewrite) }
        XCTAssertTrue(fake.prompts.isEmpty)
    }

    func testUnreadableReplyThrows() async {
        let fake = InMemoryTextCompletion()
        fake.reply = "sure!"
        do {
            _ = try await CardRewriter(completion: fake).rewrite(title: "a", notes: "")
            XCTFail("expected error")
        } catch { XCTAssertEqual(error as? CardRewriteError, .unreadableReply) }
    }

    func testEmptyTitleInReplyKeepsOriginal() throws {
        let result = try CardRewriter.parse("{\"title\":\"\",\"notes\":\"x\"}", fallbackTitle: "Old")
        XCTAssertEqual(result.title, "Old")
    }

    func testSubtasksAreRewrittenInOrder() async throws {
        let fake = InMemoryTextCompletion()
        fake.reply = "{\"title\":\"T\",\"notes\":\"\",\"items\":[\"Uno\",\"Dos\"]}"
        let result = try await CardRewriter(completion: fake).rewrite(title: "t", notes: "", items: ["uno", "dos"])
        XCTAssertEqual(result.items, ["Uno", "Dos"])
        XCTAssertTrue(fake.prompts[0].contains("uno"))
    }

    func testMismatchedSubtaskCountKeepsOriginals() throws {
        let result = try CardRewriter.parse("{\"title\":\"T\",\"items\":[\"a\"]}", fallbackTitle: "x", originalItems: ["p", "q"])
        XCTAssertEqual(result.items, ["p", "q"])
    }

    func testBoardSessionRenamesChecklistItems() async throws {
        let fake = InMemoryTextCompletion()
        fake.reply = "{\"title\":\"Nuevo\",\"notes\":\"\",\"items\":[\"Paso uno\"]}"
        let session = BoardSession(store: InMemoryBoardStore(), checklist: InMemoryChecklistStore(),
                                   rewriter: CardRewriter(completion: fake))
        await session.load()
        await session.addCard(title: "nuevo", to: session.columns[0].id)
        let cardID = try XCTUnwrap(session.cards.first).id
        await session.addChecklistItem(text: "paso uno", to: cardID)
        let result = try await session.rewriteCard(id: cardID, title: "nuevo", notes: "")
        XCTAssertEqual(result.title, "Nuevo")
        XCTAssertEqual(session.checklist(for: cardID).map(\.text), ["Paso uno"])
    }
}

private final class RewriteStub: URLProtocol {
    nonisolated(unsafe) static var reply = ""
    nonisolated(unsafe) static var paths: [String] = []
    // swiftlint:disable static_over_final_class
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    // swiftlint:enable static_over_final_class
    override func stopLoading() {}
    override func startLoading() {
        Self.paths.append(request.url?.path ?? "")
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class CardRewriterClientTests: XCTestCase {
    private func makeClient(provider: AIConfig.Provider, stream: Bool = true) -> OpenAICompatibleClient {
        let settings = AppSettings(store: InMemoryPreferencesStore(), secrets: InMemorySecretStore(token: "sk-test"))
        settings.update { $0.ai.provider = provider; $0.features.streamReplies = stream }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RewriteStub.self]
        return OpenAICompatibleClient(settings: settings, session: URLSession(configuration: configuration))
    }

    func testCompleteThroughResponsesAPI() async throws {
        RewriteStub.paths = []
        RewriteStub.reply = #"{"output":[{"type":"message","content":[{"type":"output_text","text":"{\"title\":\"A\",\"notes\":\"\",\"items\":[]}"}]}]}"#
        let result = try await CardRewriter(completion: makeClient(provider: .openAI)).rewrite(title: "a", notes: "")
        XCTAssertEqual(result.title, "A")
    }

    func testCompleteThroughChatCompletions() async throws {
        RewriteStub.reply = #"{"choices":[{"message":{"content":"{\"title\":\"B\",\"notes\":\"\",\"items\":[]}"}}]}"#
        let result = try await CardRewriter(completion: makeClient(provider: .compatible)).rewrite(title: "b", notes: "")
        XCTAssertEqual(result.title, "B")
    }
}
