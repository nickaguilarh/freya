import XCTest

/// Serves canned responses to the client, one per request, and records the request bodies.
private final class StubProtocol: URLProtocol {
    struct Reply { var status = 200; var body: String }
    nonisolated(unsafe) static var replies: [Reply] = []
    nonisolated(unsafe) static var bodies: [[String: Any]] = []

    // swiftlint:disable static_over_final_class
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    // swiftlint:enable static_over_final_class
    override func stopLoading() {}

    override func startLoading() {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            stream.close()
        }
        Self.bodies.append((try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
        let reply = Self.replies.isEmpty ? Reply(status: 500, body: "{}") : Self.replies.removeFirst()
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
private final class FakeTools: AIToolRunning {
    var tools: [AIToolSpec] = [AIToolSpec(name: "echo", description: "Echo", inputSchemaJSON: #"{"type":"object"}"#, readOnly: true)]
    var calls: [(String, String)] = []
    var result = AIToolResult.ok("pong")

    func call(name: String, argumentsJSON: String) async -> AIToolResult {
        calls.append((name, argumentsJSON))
        return result
    }
}

@MainActor
final class OpenAIToolLoopTests: XCTestCase {
    private func makeClient(tools: FakeTools?, stream: Bool, assistantEnabled: Bool = true) -> OpenAICompatibleClient {
        let settings = AppSettings(store: InMemoryPreferencesStore(), secrets: InMemorySecretStore(token: "sk-test"))
        settings.update {
            $0.features.streamReplies = stream
            $0.aiTools.assistantEnabled = assistantEnabled
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        StubProtocol.replies = []
        StubProtocol.bodies = []
        return OpenAICompatibleClient(settings: settings, session: URLSession(configuration: configuration), tools: tools)
    }

    private func collect(_ client: OpenAICompatibleClient) async throws -> String {
        var text = ""
        for try await chunk in client.reply(to: [ChatMessage(role: .user, text: "hi")]) { text += chunk }
        return text
    }

    private func sse(_ lines: [String]) -> String { lines.map { "data: \($0)\n\n" }.joined() + "data: [DONE]\n\n" }

    private let toolStream = [
        #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"echo","arguments":"{\"a\":"}}]}}]}"#,
        #"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"1}"}}]}}]}"#
    ]

    func testStreamingToolRoundThenAnswer() async throws {
        let tools = FakeTools()
        let client = makeClient(tools: tools, stream: true)
        StubProtocol.replies = [
            .init(body: sse(toolStream)),
            .init(body: sse([#"{"choices":[{"delta":{"content":"Done"}}]}"#]))
        ]
        let text = try await collect(client)
        XCTAssertEqual(text, "Done")
        XCTAssertEqual(tools.calls.map(\.0), ["echo"])
        XCTAssertEqual(tools.calls.map(\.1), [#"{"a":1}"#])
        XCTAssertNotNil(StubProtocol.bodies[0]["tools"])
        let messages = try XCTUnwrap(StubProtocol.bodies[1]["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.last?["role"] as? String, "tool")
        XCTAssertEqual(messages.last?["tool_call_id"] as? String, "c1")
        XCTAssertEqual(messages.last?["content"] as? String, "pong")
    }

    func testNonStreamingToolRoundAndErrorPrefix() async throws {
        let tools = FakeTools()
        tools.result = .failure("nope")
        let client = makeClient(tools: tools, stream: false)
        StubProtocol.replies = [
            .init(body: #"{"choices":[{"message":{"content":null,"tool_calls":[{"id":"c1","function":{"name":"echo","arguments":"{}"}}]}}]}"#),
            .init(body: #"{"choices":[{"message":{"content":"sorry"}}]}"#)
        ]
        let text = try await collect(client)
        XCTAssertEqual(text, "sorry")
        let messages = try XCTUnwrap(StubProtocol.bodies[1]["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.last?["content"] as? String, "Error: nope")
    }

    func testNoToolsMeansNoToolsInTheRequest() async throws {
        let tools = FakeTools()
        let disabled = makeClient(tools: tools, stream: false, assistantEnabled: false)
        StubProtocol.replies = [.init(body: #"{"choices":[{"message":{"content":"a"}}]}"#)]
        _ = try await collect(disabled)
        XCTAssertNil(StubProtocol.bodies[0]["tools"])

        let none = makeClient(tools: nil, stream: false)
        StubProtocol.replies = [.init(body: #"{"choices":[{"message":{"content":"a"}}]}"#)]
        _ = try await collect(none)
        XCTAssertNil(StubProtocol.bodies[0]["tools"])
    }

    func testStopsAfterTheRoundLimit() async throws {
        let tools = FakeTools()
        let client = makeClient(tools: tools, stream: false)
        let again = #"{"choices":[{"message":{"content":null,"tool_calls":[{"id":"c","function":{"name":"echo","arguments":"{}"}}]}}]}"#
        StubProtocol.replies = Array(repeating: .init(body: again), count: 10)
        let text = try await collect(client)
        XCTAssertEqual(StubProtocol.bodies.count, OpenAICompatibleClient.maxToolRounds)
        XCTAssertTrue(text.contains("Stopped"))
    }

    func testHTTP400RetriesOnceWithoutTools() async throws {
        let tools = FakeTools()
        let client = makeClient(tools: tools, stream: false)
        StubProtocol.replies = [
            .init(status: 400, body: #"{"error":{"message":"tools not supported"}}"#),
            .init(body: #"{"choices":[{"message":{"content":"plain"}}]}"#)
        ]
        let text = try await collect(client)
        XCTAssertEqual(text, "plain")
        XCTAssertNotNil(StubProtocol.bodies[0]["tools"])
        XCTAssertNil(StubProtocol.bodies[1]["tools"])
    }

    func testOtherHTTPErrorsStillFail() async {
        let client = makeClient(tools: FakeTools(), stream: false)
        StubProtocol.replies = [.init(status: 401, body: "{}")]
        do {
            _ = try await collect(client)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(StubProtocol.bodies.count, 1)
        }
    }
}
