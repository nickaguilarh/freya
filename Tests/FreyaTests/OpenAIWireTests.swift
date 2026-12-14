// swiftlint:disable line_length
import XCTest

final class OpenAIWireTests: XCTestCase {
    private func config(base: String = "https://api.openai.com/v1", stream: Bool = true, requiresToken: Bool = true,
                        instructions: String = "Be brief.") -> AssistantRequestConfig {
        AssistantRequestConfig(baseURL: base, model: "m", instructions: instructions, stream: stream, requiresToken: requiresToken)
    }

    private func body(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }

    // MARK: Requests

    func testBuildsAChatCompletionsRequest() throws {
        let request = try OpenAIWire.makeChatRequest(config: config(), token: "sk-test",
                                                     history: [ChatMessage(role: .user, text: "hi")])
        XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/chat/completions")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        let json = try body(request)
        XCTAssertEqual(json["model"] as? String, "m")
        XCTAssertEqual(json["stream"] as? Bool, true)
        let messages = try XCTUnwrap(json["messages"] as? [[String: String]])
        XCTAssertEqual(messages, [["role": "system", "content": "Be brief."], ["role": "user", "content": "hi"]])
    }

    func testBuildsATranscriptionRequestWithTheAudioAsAFilePart() throws {
        let request = try OpenAIWire.makeTranscriptionRequest(config: config(), token: "sk-test",
                                                              audio: Data("RIFFdata".utf8), model: "whisper-1")
        XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/audio/transcriptions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)
        let text = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
        XCTAssertTrue(text.contains("name=\"model\"\r\n\r\nwhisper-1"))
        XCTAssertTrue(text.contains("filename=\"speech.wav\""))
        XCTAssertTrue(text.contains("RIFFdata"))
    }

    func testParsesATranscription() throws {
        XCTAssertEqual(try OpenAIWire.parseTranscription(Data(#"{"text":" hola mundo \n"}"#.utf8)), "hola mundo")
        XCTAssertThrowsError(try OpenAIWire.parseTranscription(Data("{}".utf8)))
    }

    func testBuildsASpeechRequest() throws {
        let request = try OpenAIWire.makeSpeechRequest(config: config(), token: "sk-test", text: "hi", model: "gpt-4o-mini-tts", voice: "nova",
                                                       instructions: "warm, natural conversational pace")
        XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/audio/speech")
        let json = try body(request)
        XCTAssertEqual(json["model"] as? String, "gpt-4o-mini-tts")
        XCTAssertEqual(json["instructions"] as? String, "warm, natural conversational pace")
        XCTAssertEqual(json["voice"] as? String, "nova")
        XCTAssertEqual(json["input"] as? String, "hi")
    }

    func testAudioRequestsNeedTheTokenForOpenAI() {
        XCTAssertThrowsError(try OpenAIWire.makeTranscriptionRequest(config: config(), token: nil, audio: Data(), model: "whisper-1"))
    }

    func testTrailingSlashInTheBaseURLIsHandled() throws {
        let request = try OpenAIWire.makeChatRequest(config: config(base: "https://x.test/v1/"), token: "t", history: [])
        XCTAssertEqual(request.url?.absoluteString, "https://x.test/v1/chat/completions")
    }

    func testErrorMessagesAreNotSentAsConversation() throws {
        let history = [ChatMessage(role: .user, text: "a"), ChatMessage(role: .error, text: "boom"),
                       ChatMessage(role: .assistant, text: "b")]
        let messages = try XCTUnwrap(body(OpenAIWire.makeChatRequest(config: config(instructions: ""), token: "t", history: history))["messages"] as? [[String: String]])
        XCTAssertEqual(messages.map { $0["role"] }, ["user", "assistant"])
    }

    func testOnlyTheMostRecentMessagesAreSent() throws {
        let history = (0..<50).map { ChatMessage(role: .user, text: "m\($0)") }
        let messages = try XCTUnwrap(body(OpenAIWire.makeChatRequest(config: config(instructions: ""), token: "t", history: history))["messages"] as? [[String: String]])
        XCTAssertEqual(messages.count, OpenAIWire.maxHistory)
        XCTAssertEqual(messages.last?["content"], "m49")
    }

    func testNonStreamingRequestsOmitTheEventStreamHeader() throws {
        let request = try OpenAIWire.makeChatRequest(config: config(stream: false), token: "t", history: [])
        XCTAssertNil(request.value(forHTTPHeaderField: "Accept"))
        XCTAssertEqual(try body(request)["stream"] as? Bool, false)
    }

    // MARK: Tokens and URLs

    func testOpenAIRequiresAToken() {
        XCTAssertThrowsError(try OpenAIWire.makeChatRequest(config: config(), token: nil, history: [])) {
            XCTAssertEqual($0 as? AssistantError, .missingToken)
        }
        XCTAssertThrowsError(try OpenAIWire.makeChatRequest(config: config(), token: "", history: []))
    }

    func testLocalServersWorkWithoutAToken() throws {
        let request = try OpenAIWire.makeChatRequest(config: config(base: "http://localhost:11434/v1", requiresToken: false),
                                                     token: nil, history: [])
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
    }

    func testPlainHTTPIsAllowedOnlyForLocalHosts() throws {
        for host in ["http://localhost:1234/v1", "http://127.0.0.1:8080/v1", "http://[::1]:8080/v1", "http://mac.local/v1"] {
            XCTAssertNoThrow(try OpenAIWire.validate(baseURL: host), host)
        }
        XCTAssertThrowsError(try OpenAIWire.validate(baseURL: "http://example.com/v1")) {
            XCTAssertEqual($0 as? AssistantError, .insecureBaseURL)
        }
    }

    func testTheTokenIsNeverAttachedToAnInsecureURL() {
        XCTAssertThrowsError(try OpenAIWire.makeChatRequest(config: config(base: "http://example.com/v1"), token: "sk-secret", history: []))
    }

    func testGarbageBaseURLsAreRejected() {
        for bad in ["", "not a url", "ftp://x.test/v1", "https://"] {
            XCTAssertThrowsError(try OpenAIWire.validate(baseURL: bad), bad)
        }
    }

    func testModelsRequestForTestConnection() throws {
        let request = try OpenAIWire.makeModelsRequest(config: config(), token: "sk-test")
        XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/models")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test")
    }

    // MARK: Streaming

    func testParsesADeltaLine() {
        let line = #"data: {"choices":[{"delta":{"content":"Hel"}}]}"#
        XCTAssertEqual(OpenAIWire.parseStreamLine(line), .delta("Hel"))
    }

    func testParsesDone() {
        XCTAssertEqual(OpenAIWire.parseStreamLine("data: [DONE]"), .done)
    }

    func testIgnoresKeepAlivesRoleChunksAndGarbage() {
        XCTAssertEqual(OpenAIWire.parseStreamLine(""), .ignore)
        XCTAssertEqual(OpenAIWire.parseStreamLine(": keep-alive"), .ignore)
        XCTAssertEqual(OpenAIWire.parseStreamLine(#"data: {"choices":[{"delta":{"role":"assistant"}}]}"#), .ignore)
        XCTAssertEqual(OpenAIWire.parseStreamLine(#"data: {"choices":[{"delta":{"content":""}}]}"#), .ignore)
        XCTAssertEqual(OpenAIWire.parseStreamLine("data: {broken"), .ignore)
    }

    func testAcceptsDataWithoutASpace() {
        XCTAssertEqual(OpenAIWire.parseStreamLine(#"data:{"choices":[{"delta":{"content":"x"}}]}"#), .delta("x"))
    }

    // MARK: Responses and errors

    func testParsesACompleteResponse() throws {
        let data = Data(#"{"choices":[{"message":{"role":"assistant","content":"Hi!"}}]}"#.utf8)
        XCTAssertEqual(try OpenAIWire.parseCompletion(data), "Hi!")
    }

    func testRejectsAMalformedResponse() {
        XCTAssertThrowsError(try OpenAIWire.parseCompletion(Data("nope".utf8))) {
            XCTAssertEqual($0 as? AssistantError, .badResponse)
        }
    }

    func testShowsTheServersOwnErrorMessage() {
        let body = Data(#"{"error":{"message":"Incorrect API key provided","type":"invalid_request_error"}}"#.utf8)
        XCTAssertEqual(OpenAIWire.httpError(status: 401, body: body), .http(status: 401, message: "Incorrect API key provided"))
    }

    func testUnderstandsOtherErrorShapes() {
        XCTAssertEqual(OpenAIWire.httpError(status: 500, body: Data(#"{"error":"model not found"}"#.utf8)),
                       .http(status: 500, message: "model not found"))
        XCTAssertEqual(OpenAIWire.httpError(status: 502, body: Data("<html>".utf8)), .http(status: 502, message: ""))
    }

    func testErrorTextsAreReadable() {
        XCTAssertTrue(AssistantError.http(status: 401, message: "bad").errorDescription!.contains("401"))
        XCTAssertTrue(AssistantError.http(status: 429, message: "slow down").errorDescription!.contains("slow down"))
    }
}

// MARK: - Model list

extension OpenAIWireTests {
    private func models(_ json: String, chatOnly: Bool) throws -> [String] {
        try OpenAIWire.parseModels(Data(json.utf8), chatOnly: chatOnly)
    }

    func testModelsAreListedNewestFirst() throws {
        let json = #"{"data":[{"id":"old","created":1},{"id":"new","created":3},{"id":"mid","created":2}]}"#
        XCTAssertEqual(try models(json, chatOnly: false), ["new", "mid", "old"])
    }

    func testModelsWithoutADateAreSortedByNameAfterTheDatedOnes() throws {
        let json = #"{"data":[{"id":"b"},{"id":"a"},{"id":"z","created":5}]}"#
        XCTAssertEqual(try models(json, chatOnly: false), ["z", "a", "b"])
    }

    func testDuplicateIdsAppearOnce() throws {
        let json = #"{"data":[{"id":"x","created":1},{"id":"x","created":1}]}"#
        XCTAssertEqual(try models(json, chatOnly: false), ["x"])
    }

    func testOpenAIListIsReducedToChatModels() throws {
        let ids = ["gpt-4o", "gpt-4o-mini", "o3-mini", "chatgpt-4o-latest", "text-embedding-3-small", "whisper-1",
                   "tts-1", "dall-e-3", "omni-moderation-latest", "gpt-4o-audio-preview", "gpt-4o-realtime-preview",
                   "gpt-image-1", "gpt-3.5-turbo-instruct", "babbage-002", "gpt-4o-transcribe"]
        let json = "{\"data\":[" + ids.map { "{\"id\":\"\($0)\"}" }.joined(separator: ",") + "]}"
        XCTAssertEqual(Set(try models(json, chatOnly: true)), ["gpt-4o", "gpt-4o-mini", "o3-mini", "chatgpt-4o-latest"])
    }

    func testCompatibleServersShowEverythingTheyList() throws {
        let json = #"{"data":[{"id":"llama3.2"},{"id":"nomic-embed-text"}]}"#
        XCTAssertEqual(Set(try models(json, chatOnly: false)), ["llama3.2", "nomic-embed-text"])
    }

    func testMalformedModelListIsAnError() {
        XCTAssertThrowsError(try models("nope", chatOnly: false)) { XCTAssertEqual($0 as? AssistantError, .badResponse) }
        XCTAssertThrowsError(try models(#"{"models":[]}"#, chatOnly: false))
    }

    // MARK: Tools

    private var boardTool: AIToolSpec {
        AIToolSpec(name: "board_list", description: "List cards",
                   inputSchemaJSON: #"{"type":"object","properties":{"q":{"type":"string"}}}"#, readOnly: true)
    }

    func testRequestWithoutToolsHasNoToolsKey() throws {
        let request = try OpenAIWire.makeChatRequest(config: config(), token: "t", messages: [.user("hi")], tools: [])
        XCTAssertNil(try body(request)["tools"])
        let plain = try OpenAIWire.makeChatRequest(config: config(), token: "t", history: [ChatMessage(role: .user, text: "hi")])
        XCTAssertEqual(try body(request)["messages"] as? [[String: String]], try body(plain)["messages"] as? [[String: String]])
    }

    func testRequestWithToolsCarriesFunctionDefinitions() throws {
        let request = try OpenAIWire.makeChatRequest(config: config(), token: "t", messages: [.user("hi")], tools: [boardTool])
        let tools = try XCTUnwrap(try body(request)["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.count, 1)
        XCTAssertEqual(tools[0]["type"] as? String, "function")
        let function = try XCTUnwrap(tools[0]["function"] as? [String: Any])
        XCTAssertEqual(function["name"] as? String, "board_list")
        XCTAssertEqual(function["description"] as? String, "List cards")
        let parameters = try XCTUnwrap(function["parameters"] as? [String: Any])
        XCTAssertEqual(parameters["type"] as? String, "object")
        XCTAssertNotNil(parameters["properties"])
    }

    func testBrokenSchemaFallsBackToAnEmptyObjectSchema() throws {
        var tool = boardTool
        tool.inputSchemaJSON = "not json"
        let function = try XCTUnwrap(OpenAIWire.toolDefinition(tool)["function"] as? [String: Any])
        XCTAssertEqual((function["parameters"] as? [String: Any])?["type"] as? String, "object")
    }

    func testToolRoundTripMessagesAreEncoded() throws {
        let call = OpenAIWire.ToolCall(id: "c1", name: "board_list", argumentsJSON: "{}")
        let request = try OpenAIWire.makeChatRequest(
            config: config(instructions: ""), token: "t",
            messages: [.user("hi"), .assistantToolCalls(text: "", calls: [call]), .tool(callID: "c1", content: "[]")],
            tools: [boardTool])
        let messages = try XCTUnwrap(try body(request)["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 3)
        XCTAssertTrue(messages[1]["content"] is NSNull)
        let calls = try XCTUnwrap(messages[1]["tool_calls"] as? [[String: Any]])
        XCTAssertEqual(calls[0]["id"] as? String, "c1")
        XCTAssertEqual((calls[0]["function"] as? [String: Any])?["arguments"] as? String, "{}")
        XCTAssertEqual(messages[2]["role"] as? String, "tool")
        XCTAssertEqual(messages[2]["tool_call_id"] as? String, "c1")
        XCTAssertEqual(messages[2]["content"] as? String, "[]")
    }

    func testStreamTextStillParsesAsDelta() {
        XCTAssertEqual(OpenAIWire.parseStreamLine(#"data: {"choices":[{"delta":{"content":"Hi"}}]}"#), .delta("Hi"))
        XCTAssertEqual(OpenAIWire.parseStreamLine("data: [DONE]"), .done)
    }

    func testStreamToolCallFragmentsAreAccumulatedByIndex() {
        let lines = [
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","type":"function","function":{"name":"board_list","arguments":""}}]}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\"q\":"}}]}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":1,"id":"c2","function":{"name":"board_add","arguments":"{}"}}]}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\"x\"}"}}]}}]}"#
        ]
        XCTAssertEqual(OpenAIWire.parseStreamLine(lines[0]),
                       .toolCallDelta(index: 0, id: "c1", name: "board_list", argumentsFragment: ""))
        var accumulator = OpenAIWire.ToolCallAccumulator()
        for line in lines { OpenAIWire.parseStreamEvents(line).forEach { accumulator.add($0) } }
        XCTAssertEqual(accumulator.calls, [
            OpenAIWire.ToolCall(id: "c1", name: "board_list", argumentsJSON: #"{"q":"x"}"#),
            OpenAIWire.ToolCall(id: "c2", name: "board_add", argumentsJSON: "{}")
        ])
    }

    func testAccumulatorFillsMissingIdAndEmptyArguments() {
        var accumulator = OpenAIWire.ToolCallAccumulator()
        accumulator.add(index: 0, id: nil, name: "ping", argumentsFragment: "")
        XCTAssertEqual(accumulator.calls, [OpenAIWire.ToolCall(id: "call_0", name: "ping", argumentsJSON: "{}")])
    }

    func testStreamChunkWithTextAndToolCallGivesBothEvents() {
        let line = #"data: {"choices":[{"delta":{"content":"ok","tool_calls":[{"index":0,"id":"c","function":{"name":"n","arguments":"{}"}}]}}]}"#
        XCTAssertEqual(OpenAIWire.parseStreamEvents(line), [
            .delta("ok"), .toolCallDelta(index: 0, id: "c", name: "n", argumentsFragment: "{}")
        ])
    }

    func testParsesANonStreamingTurnWithToolCalls() throws {
        let json = #"{"choices":[{"message":{"role":"assistant","content":null,"tool_calls":[{"id":"c1","type":"function","function":{"name":"board_list","arguments":"{\"q\":\"a\"}"}}]}}]}"#
        let turn = try OpenAIWire.parseTurn(Data(json.utf8))
        XCTAssertEqual(turn.text, "")
        XCTAssertEqual(turn.toolCalls, [OpenAIWire.ToolCall(id: "c1", name: "board_list", argumentsJSON: #"{"q":"a"}"#)])
    }

    func testParsesANonStreamingTextTurn() throws {
        let turn = try OpenAIWire.parseTurn(Data(#"{"choices":[{"message":{"content":"hello"}}]}"#.utf8))
        XCTAssertEqual(turn, OpenAIWire.Turn(text: "hello", toolCalls: []))
        XCTAssertThrowsError(try OpenAIWire.parseTurn(Data(#"{"choices":[{"message":{"content":null}}]}"#.utf8)))
    }
}

// swiftlint:enable line_length
