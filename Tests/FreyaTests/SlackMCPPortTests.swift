import XCTest

@MainActor
final class SlackMCPPortTests: XCTestCase {
    private final class FakeTools: AIToolRunning {
        var tools: [AIToolSpec]
        var calls: [(name: String, args: [String: Any])] = []
        var searchAnswer = "#general (C01ABCDEF12), #random (C02ZZZZZZ99)"
        var sendError = false

        init(tools: [AIToolSpec]) { self.tools = tools }

        func call(name: String, argumentsJSON: String) async -> AIToolResult {
            let args = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8)) as? [String: Any]) ?? [:]
            calls.append((name, args))
            if name.hasSuffix("search_channels") { return .ok(searchAnswer) }
            return sendError ? .failure("not_in_channel") : .ok("sent")
        }
    }

    private func spec(_ name: String, _ properties: [String]) -> AIToolSpec {
        let props = properties.map { "\"\($0)\":{\"type\":\"string\"}" }.joined(separator: ",")
        return AIToolSpec(name: name, description: "", inputSchemaJSON: "{\"type\":\"object\",\"properties\":{\(props)}}", readOnly: false)
    }

    private func slackTools() -> FakeTools {
        FakeTools(tools: [spec("slack__slack_send_message_draft", ["channel_id", "message"]),
                          spec("slack__slack_send_message", ["channel_id", "message"]),
                          spec("slack__slack_search_channels", ["query"])])
    }

    func testPostsToAChannelIDWithoutLookingItUp() async throws {
        let tools = slackTools()
        try await SlackMCPClient(tools: tools).postMessage("hi", channel: "C01ABCDEF12")
        XCTAssertEqual(tools.calls.map(\.name), ["slack__slack_send_message"])
        XCTAssertEqual(tools.calls.first?.args["channel_id"] as? String, "C01ABCDEF12")
        XCTAssertEqual(tools.calls.first?.args["message"] as? String, "hi")
    }

    func testResolvesAChannelNameWithTheSearchTool() async throws {
        let tools = slackTools()
        try await SlackMCPClient(tools: tools).postMessage("hi", channel: "#random")
        XCTAssertEqual(tools.calls.map(\.name), ["slack__slack_search_channels", "slack__slack_send_message"])
        XCTAssertEqual(tools.calls.last?.args["channel_id"] as? String, "C02ZZZZZZ99")
    }

    func testAnUnknownChannelFailsBeforeSending() async {
        let tools = slackTools()
        tools.searchAnswer = "no results"
        do {
            try await SlackMCPClient(tools: tools).postMessage("hi", channel: "#nope")
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? SlackMCPError, .channelNotFound("#nope"))
        }
        XCTAssertEqual(tools.calls.map(\.name), ["slack__slack_search_channels"])
    }

    func testAToolErrorIsReported() async {
        let tools = slackTools()
        tools.sendError = true
        do {
            try await SlackMCPClient(tools: tools).postMessage("hi", channel: "C01ABCDEF12")
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? SlackMCPError, .failed("not_in_channel"))
        }
    }
}
