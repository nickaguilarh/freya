import XCTest

final class SlackWireTests: XCTestCase {
    private func body(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }

    private func data(_ json: String) -> Data { Data(json.utf8) }

    // MARK: Requests

    func testBuildsAnAuthTestRequest() throws {
        let request = try SlackWire.makeAuthTestRequest(token: " xoxb-test \n")
        XCTAssertEqual(request.url?.absoluteString, "https://slack.com/api/auth.test")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer xoxb-test")
    }

    func testBuildsAPostMessageRequest() throws {
        let request = try SlackWire.makePostMessageRequest(token: "xoxb-test", channel: " #general ", text: "*hi* &amp;")
        XCTAssertEqual(request.url?.absoluteString, "https://slack.com/api/chat.postMessage")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer xoxb-test")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/json") == true)
        let json = try body(request)
        XCTAssertEqual(json["channel"] as? String, "#general")
        XCTAssertEqual(json["text"] as? String, "*hi* &amp;")
        XCTAssertEqual(json["mrkdwn"] as? Bool, true)
    }

    func testRefusesAMissingTokenOrChannel() {
        XCTAssertThrowsError(try SlackWire.makeAuthTestRequest(token: nil)) {
            XCTAssertEqual($0 as? SlackError, .missingToken)
        }
        XCTAssertThrowsError(try SlackWire.makePostMessageRequest(token: "  ", channel: "#a", text: "x")) {
            XCTAssertEqual($0 as? SlackError, .missingToken)
        }
        XCTAssertThrowsError(try SlackWire.makePostMessageRequest(token: "t", channel: "  ", text: "x")) {
            XCTAssertEqual($0 as? SlackError, .emptyChannel)
        }
    }

    // MARK: Responses

    func testParsesAuthTest() throws {
        let workspace = try SlackWire.parseAuthTest(data(#"{"ok":true,"team":"Acme","user":"freya","team_id":"T1"}"#))
        XCTAssertEqual(workspace, SlackWorkspace(team: "Acme", user: "freya"))
    }

    func testAuthTestFailuresAreReadable() {
        XCTAssertThrowsError(try SlackWire.parseAuthTest(data(#"{"ok":false,"error":"invalid_auth"}"#))) {
            XCTAssertEqual($0 as? SlackError, .api(code: "invalid_auth"))
            XCTAssertEqual($0.localizedDescription, "Invalid Slack token.")
        }
        XCTAssertThrowsError(try SlackWire.parseAuthTest(data(#"{"ok":true}"#))) {
            XCTAssertEqual($0 as? SlackError, .badResponse)
        }
        XCTAssertThrowsError(try SlackWire.parseAuthTest(data("<html>"))) {
            XCTAssertEqual($0 as? SlackError, .badResponse)
        }
    }

    func testValidateAcceptsOk() {
        XCTAssertNoThrow(try SlackWire.validate(status: 200, body: data(#"{"ok":true,"ts":"1.2"}"#)))
    }

    func testMapsSlackErrorCodes() {
        func message(_ code: String) -> String? {
            do {
                try SlackWire.validate(status: 200, body: Data(#"{"ok":false,"error":"\#(code)"}"#.utf8))
                return nil
            } catch { return error.localizedDescription }
        }
        XCTAssertEqual(message("not_authed"), "Invalid Slack token.")
        XCTAssertEqual(message("channel_not_found"), "Channel not found or the bot is not in it: invite it with /invite.")
        XCTAssertEqual(message("not_in_channel"), "Channel not found or the bot is not in it: invite it with /invite.")
        XCTAssertEqual(message("missing_scope")?.contains("chat:write"), true)
        XCTAssertEqual(message("something_else"), "Slack error: something_else.")
    }

    func testRateLimitingUsesRetryAfter() {
        XCTAssertThrowsError(try SlackWire.validate(status: 429, retryAfter: "30", body: Data())) {
            XCTAssertEqual($0 as? SlackError, .rateLimited(retryAfter: 30))
            XCTAssertTrue($0.localizedDescription.contains("30"))
        }
        XCTAssertThrowsError(try SlackWire.validate(status: 200, retryAfter: nil,
                                                    body: data(#"{"ok":false,"error":"ratelimited"}"#))) {
            XCTAssertEqual($0 as? SlackError, .rateLimited(retryAfter: nil))
        }
    }

    func testHTTPAndGarbageResponses() {
        XCTAssertThrowsError(try SlackWire.validate(status: 503, body: Data())) {
            XCTAssertEqual($0 as? SlackError, .http(status: 503))
        }
        XCTAssertThrowsError(try SlackWire.validate(status: 200, body: data("nope"))) {
            XCTAssertEqual($0 as? SlackError, .badResponse)
        }
    }
}
