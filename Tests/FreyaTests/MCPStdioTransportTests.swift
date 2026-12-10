import XCTest

/// Needs `Integrations/MCPStdioTransport.swift` in the test target and python3 on the machine.
@MainActor
final class MCPStdioTransportTests: XCTestCase {
    private static let script = """
    import json, os, sys
    for line in sys.stdin:
        msg = json.loads(line)
        if "id" not in msg:
            continue
        method = msg["method"]
        if method == "initialize":
            result = {"protocolVersion": "2025-03-26", "capabilities": {}, "serverInfo": {"name": "stub", "version": "1"}}
        elif method == "tools/list":
            result = {"tools": [{"name": "echo", "description": "d", "inputSchema": {"type": "object"},
                                 "annotations": {"readOnlyHint": True}}]}
        elif method == "tools/call":
            text = msg["params"]["arguments"].get("text", "") + "|" + os.environ.get("FREYA_TEST_VAR", "")
            result = {"content": [{"type": "text", "text": text}]}
        else:
            result = {}
        sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": result}) + "\\n")
        sys.stdout.flush()
    """

    func testTalksToARealChildProcess() async throws {
        guard MCPStdioTransport.resolve("python3", path: MCPStdioTransport.environment(extra: [:])["PATH"] ?? "") != nil else {
            throw XCTSkip("python3 is not installed")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("freya-mcp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("server.py").path
        try Self.script.write(toFile: path, atomically: true, encoding: .utf8)

        let config = MCPServerConfig(name: "Stub", transport: .stdio(command: "python3", args: [path]))
        let transport = MCPStdioTransport(command: "python3", args: [path], environment: ["FREYA_TEST_VAR": "env-ok"], timeout: 10)
        let provider = ExternalMCPProvider(config: config) { transport }

        try await provider.connect()
        XCTAssertEqual(provider.tools.map(\.name), ["stub__echo"])
        XCTAssertEqual(provider.tools.first?.readOnly, true)
        let result = await provider.call(name: "stub__echo", argumentsJSON: #"{"text":"hi"}"#)
        XCTAssertEqual(result, .ok("hi|env-ok"))

        provider.close()
        do {
            _ = try await transport.send(MCPClientWire.toolsListRequest(id: 99))
            XCTFail("a closed transport must not answer")
        } catch {
            XCTAssertTrue((error as? MCPTransportError)?.isConnectionLost == true)
        }
    }

    func testAMissingCommandFailsClearly() async {
        let transport = MCPStdioTransport(command: "freya-no-such-command", args: [], environment: [:])
        do {
            _ = try await transport.send(MCPClientWire.initializeRequest(id: 1))
            XCTFail("expected commandNotFound")
        } catch {
            XCTAssertEqual(error as? MCPTransportError, .commandNotFound("freya-no-such-command"))
        }
    }

    func testPathIsWidenedWithCommonLocations() {
        let path = MCPStdioTransport.environment(extra: ["A": "b"], base: ["PATH": "/x"])["PATH"] ?? ""
        XCTAssertTrue(path.hasPrefix("/x:"))
        XCTAssertTrue(path.contains("/opt/homebrew/bin"))
        XCTAssertEqual(MCPStdioTransport.environment(extra: ["A": "b"], base: [:])["A"], "b")
    }
}
