import XCTest

@MainActor
final class AutomationTraceTests: XCTestCase {
    private final class Tools: AIToolRunning {
        var tools = [AIToolSpec(name: "slack__read", description: "", inputSchemaJSON: "{}", readOnly: true),
                     AIToolSpec(name: "slack__send", description: "", inputSchemaJSON: "{}", readOnly: false)]
        func call(name: String, argumentsJSON: String) async -> AIToolResult { .ok("answer for \(name)") }
    }

    func testTracingRecordsEachCallAndFlagsToolsThatWereNotOffered() async {
        let recorder = AutomationRunRecorder(title: "Daily", startedAt: Date(), policy: .readOnly)
        let tools = TracingTools(PolicyFilteredTools(Tools(), policy: .readOnly), recorder: recorder)

        _ = await tools.call(name: "slack__read", argumentsJSON: #"{"q":"x"}"#)
        let blocked = await tools.call(name: "slack__send", argumentsJSON: "{}")

        XCTAssertTrue(blocked.isError)
        XCTAssertEqual(recorder.trace.steps.map(\.name), ["slack__read", "slack__send"])
        XCTAssertEqual(recorder.trace.steps.map(\.blocked), [false, true])
        XCTAssertEqual(recorder.trace.steps.first?.result, "answer for slack__read")
    }

    func testTheReportListsHiddenToolsAndCallsAndTheChatContextIsBounded() {
        var trace = AutomationRunTrace(title: "Daily", startedAt: Date(), policy: .readOnly)
        trace.prompt = "Reply in the thread of today's stand-up"
        trace.offeredTools = ["slack__read"]
        trace.hiddenTools = ["slack__send"]
        trace.steps = [.init(name: "slack__read", argumentsJSON: "{}", result: String(repeating: "x", count: 5000), isError: false, blocked: false)]
        trace.finalText = "done"

        let report = trace.report()
        XCTAssertTrue(report.contains("Hidden by the read-only policy"))
        XCTAssertTrue(report.contains("slack__send"))
        XCTAssertTrue(report.contains("1. slack__read"))
        XCTAssertTrue(report.contains("## Result"))
        XCTAssertLessThanOrEqual(trace.chatContext(limit: 1000).count, 1001)
    }

    func testTheChatContextHasReadableSectionsAndKeepsLineBreaks() {
        var trace = AutomationRunTrace(title: "Daily", startedAt: Date(), policy: .readOnly)
        trace.prompt = "Line one\nLine two"
        trace.offeredTools = ["slack__read", "git_recent_commits"]
        trace.steps = [.init(name: "slack__read", argumentsJSON: "{}", result: "ok", isError: false, blocked: false)]
        let context = trace.chatContext()
        XCTAssertTrue(context.contains("## Instructions\nLine one\nLine two"))
        XCTAssertTrue(context.contains("## Tools offered (2)\nslack__read\ngit_recent_commits"))
        XCTAssertTrue(context.contains("## Tool calls (1)\n1. slack__read\n   args: {}\n   result: ok"))
    }

    func testFollowUpsSeeTheRunContextButTheUserDoesNot() {
        let message = ChatMessage(role: .assistant, text: "Summary", context: "Called slack__read")
        XCTAssertEqual(message.text, "Summary")
        let wire = OpenAIWire.wireMessages(from: [message])
        guard case .assistant(let sent) = wire.first else { return XCTFail("expected an assistant message") }
        XCTAssertTrue(sent.contains("Summary"))
        XCTAssertTrue(sent.contains("Called slack__read"))
    }
}

@MainActor
final class AutomationParameterTests: XCTestCase {
    func testPlaceholdersAreReplacedAndOverridesWin() {
        let parameters = [AutomationParameter(name: "channel", value: "#rdd-daily", note: "where to post")]
        let saved = AutomationParameter.resolve(prompt: "Reply in {{channel}}", parameters: parameters, overrides: [:])
        XCTAssertTrue(saved.hasPrefix("Reply in #rdd-daily"))
        XCTAssertTrue(saved.contains("- channel: #rdd-daily (where to post)"))
        let changed = AutomationParameter.resolve(prompt: "Reply in {{channel}}", parameters: parameters, overrides: ["channel": "#other"])
        XCTAssertTrue(changed.hasPrefix("Reply in #other"))
    }

    func testWithoutParametersThePromptIsUntouched() {
        XCTAssertEqual(AutomationParameter.resolve(prompt: "Hello {{x}}", parameters: [], overrides: ["x": "y"]), "Hello {{x}}")
    }

    func testAShortcutExposesItsParametersAndPassesTheOverrides() async throws {
        let store = InMemoryAutomationStore()
        let runner = InMemoryAutomationRunner()
        let session = AutomationSession(store: store, runner: runner, tools: AIToolRegistry(), notifications: InMemoryNotifications(),
                                        scheduler: ImmediateSchedulerForParameterTests(), delivery: .none)
        var item = session.draft(title: "Daily")
        item.action = .prompt(text: "Post to {{channel}}")
        item.parameters = [AutomationParameter(name: "channel", value: "#a")]
        item.shortcutName = "daily"
        await session.add(item)
        let provider = ShortcutProvider(session: session)
        XCTAssertTrue(try XCTUnwrap(provider.tools.first).inputSchemaJSON.contains("channel"))
        _ = await provider.call(name: "shortcut_daily", argumentsJSON: ##"{"channel":"#b"}"##)
        XCTAssertTrue(runner.calls.last?.prompt.hasPrefix("Post to #b") == true)
    }
}

@MainActor
private final class ImmediateSchedulerForParameterTests: SchedulerPort {
    func schedule(after delay: Duration, _ work: @escaping @MainActor () -> Void) -> () -> Void { {} }
}

@MainActor
final class AllowedToolsTests: XCTestCase {
    private final class Tools: AIToolRunning {
        var tools = [AIToolSpec(name: "board_list", description: "", inputSchemaJSON: "{}", readOnly: true),
                     AIToolSpec(name: "board_delete", description: "", inputSchemaJSON: "{}", readOnly: false),
                     AIToolSpec(name: "slack__slack_send_message", description: "", inputSchemaJSON: "{}", readOnly: false)]
        func call(name: String, argumentsJSON: String) async -> AIToolResult { .ok(name) }
    }

    func testAnExplicitListReplacesThePolicyEvenForWriteTools() async {
        let filtered = PolicyFilteredTools(Tools(), policy: .readOnly, allowed: ["board_delete"])
        XCTAssertEqual(filtered.tools.map(\.name), ["board_delete"])
        let allowed = await filtered.call(name: "board_delete", argumentsJSON: "{}")
        XCTAssertFalse(allowed.isError)
        let denied = await filtered.call(name: "board_list", argumentsJSON: "{}")
        XCTAssertTrue(denied.isError)
    }

    func testNoListKeepsThePolicy() {
        XCTAssertEqual(PolicyFilteredTools(Tools(), policy: .readOnly).tools.map(\.name), ["board_list"])
    }

    func testTheEditorFormFlagsAnEmptyToolSelection() {
        let draft = Automation(id: UUID(), title: "t", schedule: .manual, action: .prompt(text: "go"), deliveries: [.notification],
                               toolPolicy: .readOnly, projectID: nil, isEnabled: true, shortcutName: nil, lastRunAt: nil, lastResult: nil,
                               lastError: nil, createdAt: Date(), updatedAt: Date())
        var form = AutomationForm(draft)
        form.actionKind = .prompt
        form.text = "go"
        form.base.allowedTools = ["board_list"]
        XCTAssertFalse(form.issues.contains { $0.contains("at least one tool") })
        form.base.allowedTools = []
        XCTAssertTrue(form.issues.contains { $0.contains("at least one tool") })
    }
}

@MainActor
final class ProjectDefaultingToolsTests: XCTestCase {
    private final class Recorder: AIToolRunning {
        var tools = [AIToolSpec(name: "git_recent_commits", description: "",
                                inputSchemaJSON: #"{"properties":{"project_id":{},"repo_path":{}}}"#, readOnly: true),
                     AIToolSpec(name: "project_delete", description: "", inputSchemaJSON: #"{"properties":{"project_id":{}}}"#, readOnly: false)]
        var calls: [(String, String)] = []
        func call(name: String, argumentsJSON: String) async -> AIToolResult { calls.append((name, argumentsJSON)); return .ok("") }
    }

    func testAReadToolWithoutAProjectGetsTheAutomationsProject() async throws {
        let base = Recorder()
        let id = UUID()
        let tools = ProjectDefaultingTools(base, projectID: id)
        _ = await tools.call(name: "git_recent_commits", argumentsJSON: #"{"since":"2026-12-09"}"#)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(base.calls.last).1.utf8)) as? [String: Any])
        XCTAssertEqual(object["project_id"] as? String, id.uuidString)
        XCTAssertEqual(object["since"] as? String, "2026-12-09")
    }

    func testItNeverOverridesTheModelOrTouchesWriteTools() async {
        let base = Recorder()
        let tools = ProjectDefaultingTools(base, projectID: UUID())
        _ = await tools.call(name: "git_recent_commits", argumentsJSON: #"{"repo_path":"/x"}"#)
        XCTAssertEqual(base.calls.last?.1, #"{"repo_path":"/x"}"#)
        _ = await tools.call(name: "project_delete", argumentsJSON: "{}")
        XCTAssertEqual(base.calls.last?.1, "{}")
        _ = await ProjectDefaultingTools(base, projectID: nil).call(name: "git_recent_commits", argumentsJSON: "{}")
        XCTAssertEqual(base.calls.last?.1, "{}")
    }
}
