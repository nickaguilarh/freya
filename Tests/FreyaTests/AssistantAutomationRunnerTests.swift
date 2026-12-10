import XCTest

private final class RunnerStub: URLProtocol {
    nonisolated(unsafe) static var replies: [String] = []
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
        let body = Self.replies.isEmpty ? "{}" : Self.replies.removeFirst()
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
private final class RunnerTools: AIToolRunning {
    var tools = [
        AIToolSpec(name: "read_it", description: "", inputSchemaJSON: #"{"type":"object"}"#, readOnly: true),
        AIToolSpec(name: "write_it", description: "", inputSchemaJSON: #"{"type":"object"}"#, readOnly: false)
    ]
    private(set) var calls: [String] = []

    func call(name: String, argumentsJSON: String) async -> AIToolResult {
        calls.append(name)
        return .ok("data")
    }
}

@MainActor
final class AssistantAutomationRunnerTests: XCTestCase {
    private func makeRunner(tools: RunnerTools, assistantEnabled: Bool) -> (AssistantAutomationRunner, ProjectSession) {
        let settings = AppSettings(store: InMemoryPreferencesStore(), secrets: InMemorySecretStore(token: "sk-test"))
        settings.update {
            $0.aiTools.assistantEnabled = assistantEnabled
            $0.ai.provider = .compatible
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RunnerStub.self]
        RunnerStub.replies = []
        RunnerStub.bodies = []
        let client = OpenAICompatibleClient(settings: settings, session: URLSession(configuration: configuration))
        let projects = ProjectSession(store: InMemoryProjectStore())
        let fixed = Date(timeIntervalSince1970: 1_800_000_000)
        return (AssistantAutomationRunner(client: client, registry: tools, projects: projects, now: { fixed }), projects)
    }

    private func toolCall(_ name: String) -> String {
        #"{"choices":[{"message":{"content":null,"tool_calls":[{"id":"c1","type":"function","function":{"name":"\#(name)","arguments":"{}"}}]}}]}"#
    }

    private let final = #"{"choices":[{"message":{"content":"Weekly summary text"}}]}"#

    func testRunsToolsEvenWhenInAppAssistantIsOffAndFiltersByPolicy() async throws {
        let tools = RunnerTools()
        let (runner, projects) = makeRunner(tools: tools, assistantEnabled: false)
        var project = projects.draft(name: "IDBi")
        project.repoPaths = ["/repo/a"]
        project.slackChannel = "#idbi"
        await projects.add(project)
        RunnerStub.replies = [toolCall("write_it"), toolCall("read_it"), final]

        let text = try await runner.run(prompt: "Summarise", policy: .readOnly, projectID: project.id)

        XCTAssertEqual(text, "Weekly summary text")
        XCTAssertEqual(tools.calls, ["read_it"], "the writer is refused by the read-only policy")
        let first = try XCTUnwrap(RunnerStub.bodies.first)
        let names = (first["tools"] as? [[String: Any]])?.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
        XCTAssertEqual(names, ["read_it"])
        let system = ((first["messages"] as? [[String: Any]])?.first?["content"] as? String) ?? ""
        for expected in ["unattended", "IDBi", "/repo/a", "#idbi", "time zone"] {
            XCTAssertTrue(system.contains(expected), expected)
        }
    }

    func testPolicyAllOffersEveryTool() async throws {
        let tools = RunnerTools()
        let (runner, _) = makeRunner(tools: tools, assistantEnabled: true)
        RunnerStub.replies = [toolCall("write_it"), final]
        _ = try await runner.run(prompt: "Do it", policy: .all, projectID: nil)
        XCTAssertEqual(tools.calls, ["write_it"])
    }
}
