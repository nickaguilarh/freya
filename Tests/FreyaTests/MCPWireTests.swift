// swiftlint:disable line_length
import XCTest

@MainActor
private final class FakeTools: AIToolRunning {
    var tools: [AIToolSpec] = [
        AIToolSpec(name: "echo", description: "Echoes", inputSchemaJSON: #"{"type":"object","properties":{"text":{"type":"string"}}}"#, readOnly: true),
        AIToolSpec(name: "wipe", description: "Writes", inputSchemaJSON: "not json", readOnly: false)
    ]
    private(set) var calls: [(String, String)] = []

    func call(name: String, argumentsJSON: String) async -> AIToolResult {
        calls.append((name, argumentsJSON))
        return name == "echo" ? .ok("hello") : .failure("Unknown tool '\(name)'.")
    }
}

@MainActor
final class MCPWireTests: XCTestCase {
    private func makeHandler(_ tools: FakeTools? = nil) -> MCPHandler {
        MCPHandler(tools: tools ?? FakeTools(), version: "1.2.3")
    }

    private func send(_ handler: MCPHandler, _ json: String) async throws -> Any? {
        guard let data = await handler.handle(body: Data(json.utf8)) else { return nil }
        return try JSONSerialization.jsonObject(with: data)
    }

    private func object(_ value: Any?) throws -> [String: Any] { try XCTUnwrap(value as? [String: Any]) }

    func testInitializeEchoesASupportedVersion() async throws {
        let reply = try object(try await send(makeHandler(), #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05"}}"#))
        let result = try object(reply["result"])
        XCTAssertEqual(reply["id"] as? Int, 1)
        XCTAssertEqual(result["protocolVersion"] as? String, "2024-11-05")
        XCTAssertNotNil(try object(result["capabilities"])["tools"])
        let info = try object(result["serverInfo"])
        XCTAssertEqual(info["name"] as? String, "freya")
        XCTAssertEqual(info["version"] as? String, "1.2.3")
    }

    func testInitializeFallsBackToTheLatestVersion() async throws {
        let reply = try object(try await send(makeHandler(), #"{"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#))
        XCTAssertEqual(try object(reply["result"])["protocolVersion"] as? String, "2025-03-26")
        XCTAssertEqual(reply["id"] as? String, "a")
    }

    func testToolsListDescribesEachTool() async throws {
        let reply = try object(try await send(makeHandler(), #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#))
        let tools = try XCTUnwrap(try object(reply["result"])["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.map { $0["name"] as? String }, ["echo", "wipe"])
        XCTAssertEqual(try object(tools[0]["annotations"])["readOnlyHint"] as? Bool, true)
        XCTAssertEqual(try object(tools[1]["annotations"])["readOnlyHint"] as? Bool, false)
        XCTAssertEqual(try object(tools[0]["inputSchema"])["type"] as? String, "object")
        XCTAssertEqual(try object(tools[1]["inputSchema"])["type"] as? String, "object")
    }

    func testToolsListReflectsLiveChanges() async throws {
        let fake = FakeTools()
        let handler = makeHandler(fake)
        fake.tools.removeLast()
        let reply = try object(try await send(handler, #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#))
        XCTAssertEqual((try object(reply["result"])["tools"] as? [Any])?.count, 1)
    }

    func testToolsCallReturnsTextContent() async throws {
        let fake = FakeTools()
        let reply = try object(try await send(makeHandler(fake), #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"echo","arguments":{"text":"hi"}}}"#))
        let result = try object(reply["result"])
        XCTAssertEqual(result["isError"] as? Bool, false)
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        XCTAssertEqual(content.first?["type"] as? String, "text")
        XCTAssertEqual(content.first?["text"] as? String, "hello")
        XCTAssertEqual(fake.calls.first?.0, "echo")
        XCTAssertEqual(fake.calls.first?.1, #"{"text":"hi"}"#)
    }

    func testToolsCallWithoutArgumentsSendsAnEmptyObject() async throws {
        let fake = FakeTools()
        _ = try await send(makeHandler(fake), #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"echo"}}"#)
        XCTAssertEqual(fake.calls.first?.1, "{}")
    }

    func testUnknownToolIsAnErrorResultNotAProtocolError() async throws {
        let reply = try object(try await send(makeHandler(), #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"nope"}}"#))
        XCTAssertNil(reply["error"])
        XCTAssertEqual(try object(reply["result"])["isError"] as? Bool, true)
    }

    func testToolsCallValidatesParams() async throws {
        for json in [#"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{}}"#,
                     #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"echo","arguments":[1]}}"#] {
            let reply = try object(try await send(makeHandler(), json))
            XCTAssertEqual(try object(reply["error"])["code"] as? Int, -32602)
        }
    }

    func testNotificationsGetNoResponse() async throws {
        let none = try await send(makeHandler(), #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        XCTAssertNil(none)
    }

    func testPingReturnsAnEmptyResult() async throws {
        let reply = try object(try await send(makeHandler(), #"{"jsonrpc":"2.0","id":6,"method":"ping"}"#))
        XCTAssertTrue(try object(reply["result"]).isEmpty)
    }

    func testBadJSONIsAParseError() async throws {
        let reply = try object(try await send(makeHandler(), "{nope"))
        XCTAssertEqual(try object(reply["error"])["code"] as? Int, -32700)
        XCTAssertTrue(reply["id"] is NSNull)
    }

    func testNonRequestsAreInvalid() async throws {
        for json in ["42", #"{"id":1,"method":"ping"}"#, "[]"] {
            let reply = try object(try await send(makeHandler(), json))
            XCTAssertEqual(try object(reply["error"])["code"] as? Int, -32600, json)
        }
    }

    func testUnknownMethodIsMethodNotFound() async throws {
        let reply = try object(try await send(makeHandler(), #"{"jsonrpc":"2.0","id":7,"method":"resources/list"}"#))
        XCTAssertEqual(try object(reply["error"])["code"] as? Int, -32601)
    }

    func testBatchAnswersEachRequestAndSkipsNotifications() async throws {
        let json = #"[{"jsonrpc":"2.0","id":1,"method":"ping"},{"jsonrpc":"2.0","method":"notifications/initialized"},{"jsonrpc":"2.0","id":2,"method":"nope"}]"#
        let raw = try await send(makeHandler(), json)
        let replies = try XCTUnwrap(raw as? [[String: Any]])
        XCTAssertEqual(replies.count, 2)
        XCTAssertEqual(replies[0]["id"] as? Int, 1)
        XCTAssertNotNil(replies[1]["error"])
    }

    func testBatchOfOnlyNotificationsGetsNoResponse() async throws {
        let none = try await send(makeHandler(), #"[{"jsonrpc":"2.0","method":"notifications/initialized"}]"#)
        XCTAssertNil(none)
    }
}

// swiftlint:enable line_length
