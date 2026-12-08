import XCTest

@MainActor
private final class OneTool: AIToolRunning {
    var tools: [AIToolSpec] = [AIToolSpec(name: "echo", description: "d", inputSchemaJSON: #"{"type":"object"}"#, readOnly: true)]
    func call(name: String, argumentsJSON: String) async -> AIToolResult { .ok("hello") }
}

@MainActor
final class MCPHTTPServerTests: XCTestCase {
    private var token: String? = "secret-token"
    private var server: MCPHTTPServer!
    private var port = 0

    override func setUp() async throws {
        let handler = MCPHandler(tools: OneTool(), version: "test")
        server = MCPHTTPServer(handler: handler, token: { [unowned self] in self.token })
        let running = expectation(description: "running")
        server.onStateChange = { if case .running = $0 { running.fulfill() } }
        try server.start(port: 0)
        await fulfillment(of: [running], timeout: 5)
        guard case .running(let bound) = server.state else { return XCTFail("not running: \(server.state)") }
        port = bound
    }

    override func tearDown() async throws { server.stop() }

    private func request(method: String = "POST", path: String = "/mcp", auth: String? = "Bearer secret-token",
                         headers: [String: String] = [:], body: String = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#) async throws -> (Int, Data) {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        req.httpMethod = method
        if method == "POST" { req.httpBody = Data(body.utf8) }
        if let auth { req.setValue(auth, forHTTPHeaderField: "Authorization") }
        for (name, value) in headers { req.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: req)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    func testAcceptsAnAuthorizedPost() async throws {
        let (status, data) = try await request()
        XCTAssertEqual(status, 200)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNotNil(json["result"])
    }

    func testNotificationsAnswer202() async throws {
        let (status, data) = try await request(body: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        XCTAssertEqual(status, 202)
        XCTAssertTrue(data.isEmpty)
    }

    func testRejectsMissingOrWrongToken() async throws {
        let missing = try await request(auth: nil).0
        let wrong = try await request(auth: "Bearer nope").0
        let scheme = try await request(auth: "Basic secret-token").0
        XCTAssertEqual([missing, wrong, scheme], [401, 401, 401])
    }

    func testRotatedTokenAppliesAtOnce() async throws {
        token = "rotated"
        let old = try await request().0
        let new = try await request(auth: "Bearer rotated").0
        XCTAssertEqual(old, 401)
        XCTAssertEqual(new, 200)
        token = nil
        let none = try await request(auth: "Bearer ").0
        XCTAssertEqual(none, 401)
    }

    func testRoutesAndMethods() async throws {
        let get = try await request(method: "GET").0
        let other = try await request(path: "/other").0
        XCTAssertEqual(get, 405)
        XCTAssertEqual(other, 404)
    }

    func testRejectsForeignOrigins() async throws {
        let evil = try await request(headers: ["Origin": "https://evil.example"]).0
        let local = try await request(headers: ["Origin": "http://localhost:3000"]).0
        XCTAssertEqual(evil, 403)
        XCTAssertEqual(local, 200)
    }

    func testRejectsForeignHostHeader() async throws {
        let (status, _) = try await request(headers: ["Host": "evil.example"])
        XCTAssertEqual(status, 403)
    }

    func testRejectsOversizedBodies() async throws {
        let (status, _) = try await request(body: String(repeating: "a", count: MCPHTTPServer.maxRequestBytes + 1))
        XCTAssertEqual(status, 413)
    }

    func testRefusesToStartWithoutAToken() {
        token = ""
        XCTAssertThrowsError(try server.start(port: 0)) { XCTAssertEqual($0 as? MCPHTTPServer.StartError, .missingToken) }
    }

    func testConstantTimeCompare() {
        XCTAssertTrue(MCPHTTPServer.constantTimeEquals(Array("abc".utf8), Array("abc".utf8)))
        XCTAssertFalse(MCPHTTPServer.constantTimeEquals(Array("abc".utf8), Array("abd".utf8)))
        XCTAssertFalse(MCPHTTPServer.constantTimeEquals(Array("abc".utf8), Array("abcd".utf8)))
    }
}
