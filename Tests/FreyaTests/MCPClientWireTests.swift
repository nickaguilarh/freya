import XCTest

final class MCPClientWireTests: XCTestCase {
    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testInitializeRequestShape() throws {
        let body = try object(MCPClientWire.initializeRequest(id: 1))
        XCTAssertEqual(body["jsonrpc"] as? String, "2.0")
        XCTAssertEqual(body["method"] as? String, "initialize")
        let params = try XCTUnwrap(body["params"] as? [String: Any])
        XCTAssertEqual(params["protocolVersion"] as? String, "2025-03-26")
        XCTAssertEqual((params["clientInfo"] as? [String: Any])?["name"] as? String, "freya")
    }

    func testNotificationHasNoID() throws {
        let body = try object(MCPClientWire.initializedNotification())
        XCTAssertEqual(body["method"] as? String, "notifications/initialized")
        XCTAssertNil(body["id"])
        XCTAssertNil(MCPClientWire.idKey(of: MCPClientWire.initializedNotification()))
        XCTAssertEqual(MCPClientWire.idKey(of: MCPClientWire.initializeRequest(id: 7)), "7")
    }

    func testToolsListCarriesTheCursor() throws {
        XCTAssertNil((try object(MCPClientWire.toolsListRequest(id: 2)))["params"])
        let params = try XCTUnwrap((try object(MCPClientWire.toolsListRequest(id: 2, cursor: "abc")))["params"] as? [String: Any])
        XCTAssertEqual(params["cursor"] as? String, "abc")
    }

    func testToolsCallParsesArgumentsAndRejectsNonObjects() throws {
        let data = try MCPClientWire.toolsCallRequest(id: 3, name: "x", argumentsJSON: #"{"a":1}"#)
        let params = try XCTUnwrap((try object(data))["params"] as? [String: Any])
        XCTAssertEqual(params["name"] as? String, "x")
        XCTAssertEqual((params["arguments"] as? [String: Any])?["a"] as? Int, 1)
        XCTAssertThrowsError(try MCPClientWire.toolsCallRequest(id: 3, name: "x", argumentsJSON: "[1]"))
        XCTAssertNoThrow(try MCPClientWire.toolsCallRequest(id: 3, name: "x", argumentsJSON: ""))
    }

    func testParseToolsListMapsReadOnlyHint() throws {
        let json = """
        {"jsonrpc":"2.0","id":1,"result":{"nextCursor":"n2","tools":[
          {"name":"read","description":"R","inputSchema":{"type":"object"},"annotations":{"readOnlyHint":true}},
          {"name":"write","annotations":{"readOnlyHint":false}},
          {"name":"plain","inputSchema":{"type":"object","properties":{"q":{"type":"string"}}}},
          {"description":"no name"}]}}
        """
        let page = try MCPClientWire.parseToolsList(Data(json.utf8))
        XCTAssertEqual(page.tools.map(\.name), ["read", "write", "plain"])
        XCTAssertEqual(page.tools.map(\.readOnly), [true, false, false])
        XCTAssertEqual(page.nextCursor, "n2")
        XCTAssertTrue(page.tools[2].inputSchemaJSON.contains("\"q\""))
    }

    func testParseToolCallConcatenatesText() throws {
        let json = #"{"jsonrpc":"2.0","id":1,"result":{"isError":true,"content":"#
            + #"[{"type":"text","text":"a"},{"type":"image","data":"x"},{"type":"text","text":"b"}]}}"#
        let result = try MCPClientWire.parseToolCall(Data(json.utf8))
        XCTAssertEqual(result.text, "a\n[image content omitted]\nb")
        XCTAssertTrue(result.isError)
    }

    func testRPCErrorsThrow() {
        let json = #"{"jsonrpc":"2.0","id":1,"error":{"code":-32601,"message":"nope"}}"#
        XCTAssertThrowsError(try MCPClientWire.parseToolsList(Data(json.utf8))) {
            XCTAssertEqual($0 as? MCPClientError, .rpc(code: -32601, message: "nope"))
        }
        XCTAssertThrowsError(try MCPClientWire.parseInitialize(Data("[]".utf8)))
    }

    func testToolNamesAreNamespacedSanitisedAndUnique() {
        var used = Set<String>()
        XCTAssertEqual(ExternalMCPProvider.uniqueName(prefix: "slack", tool: "post.message", used: &used), "slack__post_message")
        XCTAssertEqual(ExternalMCPProvider.uniqueName(prefix: "slack", tool: "post message", used: &used), "slack__post_message_2")
        let long = ExternalMCPProvider.uniqueName(prefix: "s", tool: String(repeating: "a", count: 100), used: &used)
        XCTAssertEqual(long.count, 64)
    }
}
