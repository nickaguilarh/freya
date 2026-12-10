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
    private func makeClient(tools: FakeTools?, stream: Bool, assistantEnabled: Bool = true,
                            provider: AIConfig.Provider = .compatible) -> OpenAICompatibleClient {
        let settings = AppSettings(store: InMemoryPreferencesStore(), secrets: InMemorySecretStore(token: "sk-test"))
        settings.update {
            $0.features.streamReplies = stream
            $0.aiTools.assistantEnabled = assistantEnabled
            $0.ai.provider = provider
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
        XCTAssertEqual(text, "plain" + OpenAICompatibleClient.noToolsNotice)
        let context = client.takeToolContext()
        XCTAssertTrue(context?.contains("tools not supported") == true)
        XCTAssertTrue(context?.contains("## Notes") == true)
        XCTAssertNotNil(StubProtocol.bodies[0]["tools"])
        XCTAssertNil(StubProtocol.bodies[1]["tools"])
    }

    func testReasoningModelsRetryWithToolsAndNoReasoning() async throws {
        let client = makeClient(tools: FakeTools(), stream: false)
        StubProtocol.replies = [
            .init(status: 400, body: #"{"error":{"message":"Function tools with reasoning_effort are not supported for x"}}"#),
            .init(body: #"{"choices":[{"message":{"content":"with tools"}}]}"#),
            .init(body: #"{"choices":[{"message":{"content":"again"}}]}"#)
        ]
        let first = try await collect(client)
        XCTAssertEqual(first, "with tools")
        XCTAssertNil(StubProtocol.bodies[0]["reasoning_effort"])
        XCTAssertNotNil(StubProtocol.bodies[1]["tools"])
        XCTAssertEqual(StubProtocol.bodies[1]["reasoning_effort"] as? String, "none")
        XCTAssertNil(client.takeToolContext())
        _ = try await collect(client)
        XCTAssertEqual(StubProtocol.bodies[2]["reasoning_effort"] as? String, "none")
    }

    // MARK: Responses API (OpenAI itself)

    private let responsesToolCall = #"{"status":"completed","output":["#
        + #"{"id":"rs_1","type":"reasoning","summary":[],"encrypted_content":"enc"},"#
        + #"{"id":"fc_1","type":"function_call","call_id":"call_1","name":"echo","arguments":"{\"a\":1}"}]}"#
    private let responsesAnswer = #"{"status":"completed","output":[{"id":"msg_1","type":"message","role":"assistant","#
        + #""content":[{"type":"output_text","text":"done"}]}]}"#

    func testOpenAIUsesTheResponsesAPIAndReplaysTheOutputItems() async throws {
        let tools = FakeTools()
        let client = makeClient(tools: tools, stream: false, provider: .openAI)
        StubProtocol.replies = [.init(body: responsesToolCall), .init(body: responsesAnswer)]
        let text = try await collect(client)
        XCTAssertEqual(text, "done")
        XCTAssertEqual(tools.calls.count, 1)
        XCTAssertEqual(tools.calls[0].0, "echo")

        let first = StubProtocol.bodies[0]
        XCTAssertNotNil(first["input"])
        XCTAssertNil(first["messages"])
        XCTAssertEqual(first["store"] as? Bool, false)
        XCTAssertNil(first["reasoning_effort"])
        let tool = try XCTUnwrap((first["tools"] as? [[String: Any]])?.first)
        XCTAssertEqual(tool["name"] as? String, "echo")
        XCTAssertEqual(tool["strict"] as? Bool, false)
        XCTAssertNil(tool["function"])

        // The second request: the model's own items come back verbatim (reasoning included), then the result.
        let input = try XCTUnwrap(StubProtocol.bodies[1]["input"] as? [[String: Any]])
        XCTAssertEqual(input.map { $0["type"] as? String ?? ($0["role"] as? String ?? "") }, ["user", "reasoning", "function_call", "function_call_output"])
        XCTAssertEqual(input[1]["encrypted_content"] as? String, "enc")
        XCTAssertEqual(input[2]["call_id"] as? String, "call_1")
        XCTAssertEqual(input[3]["call_id"] as? String, "call_1")
        XCTAssertEqual(input[3]["output"] as? String, "pong")
    }

    func testResponsesStreamingYieldsTextAndFinishesWithTheToolCalls() async throws {
        let tools = FakeTools()
        let client = makeClient(tools: tools, stream: true, provider: .openAI)
        let call = #"{"type":"response.completed","response":\#(responsesToolCall)}"#
        let answer = #"{"type":"response.completed","response":\#(responsesAnswer)}"#
        StubProtocol.replies = [
            .init(body: sse([#"{"type":"response.created"}"#, call])),
            .init(body: sse([#"{"type":"response.output_text.delta","delta":"do"}"#, #"{"type":"response.output_text.delta","delta":"ne"}"#, answer]))
        ]
        let text = try await collect(client)
        XCTAssertEqual(text, "done")
        XCTAssertEqual(tools.calls.count, 1)
    }

    func testAFailureAfterToolResultsShowsTheServerText() async {
        let client = makeClient(tools: FakeTools(), stream: false, provider: .openAI)
        StubProtocol.replies = [.init(body: responsesToolCall),
                                .init(status: 400, body: #"{"error":{"message":"reasoning item missing"}}"#)]
        do {
            _ = try await collect(client)
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("reasoning item missing"))
        }
        XCTAssertEqual(StubProtocol.bodies.count, 2) // no silent fallback after the tool round
    }

    func testResponsesRefusalOnTheFirstRequestFallsBackAndSaysSo() async throws {
        let client = makeClient(tools: FakeTools(), stream: false, provider: .openAI)
        StubProtocol.replies = [.init(status: 404, body: #"{"error":{"message":"no such route"}}"#),
                                .init(body: #"{"choices":[{"message":{"content":"plain"}}]}"#)]
        let text = try await collect(client)
        XCTAssertEqual(text, "plain")
        let context = client.takeToolContext()
        XCTAssertTrue(context?.contains("no such route") == true)
        XCTAssertTrue(context?.contains("## Notes") == true)
        XCTAssertNotNil(StubProtocol.bodies[1]["messages"])
    }

    func testCompatibleServersStayOnChatCompletions() async throws {
        let client = makeClient(tools: FakeTools(), stream: false)
        StubProtocol.replies = [.init(body: #"{"choices":[{"message":{"content":"hi"}}]}"#)]
        _ = try await collect(client)
        XCTAssertNotNil(StubProtocol.bodies[0]["messages"])
        XCTAssertNil(StubProtocol.bodies[0]["input"])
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

final class ReasoningEffortSettingTests: XCTestCase {
    func testOnlyReasoningModelsOnOpenAISendALevel() {
        var ai = AIConfig()
        ai.model = "gpt-5.6-luna"
        XCTAssertNil(ai.effectiveReasoningEffort) // automatic
        ai.reasoningEffort = .low
        XCTAssertEqual(ai.effectiveReasoningEffort, "low")
        ai.model = "gpt-4o-mini"
        XCTAssertNil(ai.effectiveReasoningEffort)
        ai.model = "o3-mini"
        XCTAssertEqual(ai.effectiveReasoningEffort, "low")
        ai.provider = .compatible
        XCTAssertNil(ai.effectiveReasoningEffort)
    }

    func testResponsesRequestCarriesTheLevel() throws {
        let config = AssistantRequestConfig(baseURL: "https://api.openai.com/v1", model: "gpt-5", instructions: "", stream: false,
                                            requiresToken: true, useResponses: true, reasoningEffort: "high")
        let request = try OpenAIWire.makeResponsesRequest(config: config, token: "t", messages: [.user("hi")], tools: [])
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual((body["reasoning"] as? [String: String])?["effort"], "high")
    }
}
