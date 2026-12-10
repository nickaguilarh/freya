import XCTest

@MainActor
private final class NoScheduler: SchedulerPort {
    func schedule(after delay: Duration, _ work: @escaping @MainActor () -> Void) -> () -> Void { {} }
}

@MainActor
private final class StubTools: AIToolRunning {
    var tools = [
        AIToolSpec(name: "read_it", description: "", inputSchemaJSON: "{}", readOnly: true),
        AIToolSpec(name: "write_it", description: "", inputSchemaJSON: "{}", readOnly: false)
    ]
    private(set) var calls: [String] = []

    func call(name: String, argumentsJSON: String) async -> AIToolResult {
        calls.append(name)
        return .ok("ran \(name)")
    }
}

@MainActor
final class AutomationToolboxTests: XCTestCase {
    private let clock = Date(timeIntervalSince1970: 1_800_000_000)
    private var runner: InMemoryAutomationRunner!
    private var session: AutomationSession!
    private var projects: ProjectSession!
    private var toolbox: AutomationToolbox!

    override func setUp() async throws {
        runner = InMemoryAutomationRunner()
        session = AutomationSession(store: InMemoryAutomationStore(), runner: runner, tools: StubTools(),
                                    notifications: InMemoryNotifications(), scheduler: NoScheduler(),
                                    delivery: .none, now: { self.clock })
        projects = ProjectSession(store: InMemoryProjectStore())
        toolbox = AutomationToolbox(session: session, now: { self.clock })
    }

    private func json(_ result: AIToolResult) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any])
    }

    private let weekly = #"""
    {"title":"Weekly summary","schedule":{"type":"daily","hour":17,"minute":0,"weekdays":["friday"]},
     "action":{"type":"prompt","text":"Summarise the week"},"deliveries":[{"type":"slack"}]}
    """#

    func testCreateWeeklyAutomationReturnsNextFire() async throws {
        let result = await toolbox.call(name: "automation_create", argumentsJSON: weekly)
        XCTAssertFalse(result.isError, result.text)
        let object = try json(result)
        XCTAssertNotNil(object["next_fire"] as? String)
        XCTAssertEqual(object["tool_policy"] as? String, "readOnly")
        XCTAssertNil(object["warning"])
        XCTAssertEqual(session.automations.count, 1)
        XCTAssertEqual(session.automations[0].schedule, .daily(hour: 17, minute: 0, weekdays: [6]))
        XCTAssertEqual(session.automations[0].deliveries, [.slack(channel: nil)])
    }

    func testCreateWithPolicyAllEchoesWarning() async throws {
        let args = #"{"title":"x","action":{"type":"prompt","text":"p"},"tool_policy":"all"}"#
        let result = await toolbox.call(name: "automation_create", argumentsJSON: args)
        XCTAssertFalse(result.isError)
        XCTAssertNotNil(try json(result)["warning"])
        XCTAssertEqual(session.automations[0].toolPolicy, .all)
    }

    func testBadInputIsAFailureTheModelCanFix() async {
        let cases = [
            #"{"title":"x"}"#,
            #"{"title":"x","action":{"type":"nope"}}"#,
            #"{"title":"x","action":{"type":"reminder","text":"a"},"schedule":{"type":"daily","hour":25}}"#,
            #"{"title":"x","action":{"type":"reminder","text":"a"},"schedule":{"type":"daily","hour":9,"weekdays":["funday"]}}"#,
            #"{"title":"x","action":{"type":"reminder","text":"a"},"schedule":{"type":"once","date":"2001-01-01T10:00:00Z"}}"#,
            #"{"title":"x","action":{"type":"reminder","text":"a"},"shortcut_name":"Bad Name"}"#,
            "not json"
        ]
        for args in cases {
            let result = await toolbox.call(name: "automation_create", argumentsJSON: args)
            XCTAssertTrue(result.isError, args)
        }
        XCTAssertTrue(session.automations.isEmpty)
        let unknown = await toolbox.call(name: "automation_nope", argumentsJSON: "{}")
        XCTAssertTrue(unknown.isError)
    }

    func testListUpdateDisableRunAndDelete() async throws {
        _ = await toolbox.call(name: "automation_create", argumentsJSON: weekly)
        let id = session.automations[0].id.uuidString

        let list = await toolbox.call(name: "automation_list", argumentsJSON: "{}")
        XCTAssertEqual((try json(list)["automations"] as? [Any])?.count, 1)

        let update = await toolbox.call(name: "automation_update", argumentsJSON: #"{"automation_id":"\#(id)","title":"Renamed","tool_policy":"all"}"#)
        XCTAssertFalse(update.isError, update.text)
        XCTAssertEqual(session.automations[0].title, "Renamed")
        XCTAssertNotNil(try json(update)["warning"])

        let off = await toolbox.call(name: "automation_set_enabled", argumentsJSON: #"{"automation_id":"\#(id)","enabled":false}"#)
        XCTAssertFalse(off.isError)
        XCTAssertFalse(session.automations[0].isEnabled)
        XCTAssertTrue(try json(off)["next_fire"] is NSNull)

        let run = await toolbox.call(name: "automation_run_now", argumentsJSON: #"{"automation_id":"\#(id)"}"#)
        XCTAssertFalse(run.isError, run.text)
        XCTAssertEqual(runner.calls.count, 1)

        let missing = await toolbox.call(name: "automation_delete", argumentsJSON: #"{"automation_id":"\#(UUID().uuidString)"}"#)
        XCTAssertTrue(missing.isError)
        let delete = await toolbox.call(name: "automation_delete", argumentsJSON: #"{"automation_id":"\#(id)"}"#)
        XCTAssertFalse(delete.isError)
        XCTAssertTrue(session.automations.isEmpty)
    }

    func testShortcutToolAppearsRunsAndDisappears() async throws {
        let shortcuts = ShortcutProvider(session: session)
        XCTAssertTrue(shortcuts.tools.isEmpty)
        let args = #"{"title":"Daily draft","action":{"type":"prompt","text":"Draft my daily"},"shortcut_name":"daily_draft"}"#
        let created = await toolbox.call(name: "automation_create", argumentsJSON: args)
        XCTAssertFalse(created.isError, created.text)
        XCTAssertEqual(shortcuts.tools.map(\.name), ["shortcut_daily_draft"])

        let run = await shortcuts.call(name: "shortcut_daily_draft", argumentsJSON: #"{"input":"focus on API"}"#)
        XCTAssertFalse(run.isError, run.text)
        XCTAssertEqual(runner.calls.last?.prompt, "Draft my daily\n\nfocus on API")
        XCTAssertEqual(session.automations[0].action, .prompt(text: "Draft my daily"), "the saved action is restored")

        let duplicate = await toolbox.call(name: "automation_create", argumentsJSON: args)
        XCTAssertTrue(duplicate.isError)

        await session.delete(id: session.automations[0].id)
        XCTAssertTrue(shortcuts.tools.isEmpty)
        let gone = await shortcuts.call(name: "shortcut_daily_draft", argumentsJSON: "{}")
        XCTAssertTrue(gone.isError)
    }

    func testProjectToolsRoundTrip() async throws {
        let tools = ProjectToolbox(session: projects)
        let created = await tools.call(name: "project_create", argumentsJSON: ##"{"name":"IDBi","repo_paths":["/tmp/a"],"slack_channel":"#idbi"}"##)
        XCTAssertFalse(created.isError, created.text)
        let id = try XCTUnwrap(json(created)["id"] as? String)
        XCTAssertEqual(projects.projects.first?.slackChannel, "#idbi")

        let relative = await tools.call(name: "project_update", argumentsJSON: #"{"project_id":"\#(id)","repo_paths":["rel/path"]}"#)
        XCTAssertTrue(relative.isError)
        let updated = await tools.call(name: "project_update", argumentsJSON: #"{"project_id":"\#(id)","slack_channel":null,"notes":"n"}"#)
        XCTAssertFalse(updated.isError, updated.text)
        XCTAssertNil(projects.projects.first?.slackChannel)
        let got = await tools.call(name: "project_get", argumentsJSON: #"{"project_id":"\#(id)"}"#)
        XCTAssertEqual(try json(got)["notes"] as? String, "n")
        let list = await tools.call(name: "project_list", argumentsJSON: "{}")
        XCTAssertEqual((try json(list)["projects"] as? [Any])?.count, 1)
        let deleted = await tools.call(name: "project_delete", argumentsJSON: #"{"project_id":"\#(id)"}"#)
        XCTAssertFalse(deleted.isError)
        XCTAssertTrue(projects.projects.isEmpty)
    }

    func testGitToolResolvesProjectRepos() async throws {
        var project = projects.draft(name: "IDBi")
        project.repoPaths = ["/repo/a", "/repo/missing"]
        await projects.add(project)
        let commit = GitCommit(hash: "abc1234", author: "Nick", date: clock.addingTimeInterval(-3600), subject: "fix: thing")
        let history = InMemoryGitHistory(commits: ["/repo/a": [commit]])
        let git = GitToolbox(history: history, projects: projects, now: { self.clock })
        XCTAssertTrue(git.tools.allSatisfy(\.readOnly))

        let result = await git.call(name: "git_recent_commits", argumentsJSON: #"{"project_id":"\#(project.id.uuidString)","since":"7d"}"#)
        XCTAssertFalse(result.isError, result.text)
        let repos = try XCTUnwrap(json(result)["repos"] as? [[String: Any]])
        XCTAssertEqual(repos.count, 2)
        XCTAssertEqual(repos[0]["count"] as? Int, 1)
        XCTAssertNotNil(repos[1]["error"])

        let none = await git.call(name: "git_recent_commits", argumentsJSON: "{}")
        XCTAssertTrue(none.isError)
        let badSince = await git.call(name: "git_recent_commits", argumentsJSON: #"{"repo_path":"/repo/a","since":"soon"}"#)
        XCTAssertTrue(badSince.isError)
        XCTAssertEqual(history.recordedRequests.count, 2)
    }

    func testSinceParsing() throws {
        let hours = try GitToolbox.parseSince("24h", now: clock)
        XCTAssertEqual(clock.timeIntervalSince(hours), 24 * 3600, accuracy: 1)
        XCTAssertLessThan(try GitToolbox.parseSince("yesterday", now: clock), clock)
        XCTAssertThrowsError(try GitToolbox.parseSince("0d", now: clock))
    }

    func testReadOnlyPolicyHidesAndRefusesWriters() async {
        let base = StubTools()
        let readOnly = PolicyFilteredTools(base, policy: .readOnly)
        XCTAssertEqual(readOnly.tools.map(\.name), ["read_it"])
        let refused = await readOnly.call(name: "write_it", argumentsJSON: "{}")
        XCTAssertTrue(refused.isError)
        let allowed = await readOnly.call(name: "read_it", argumentsJSON: "{}")
        XCTAssertFalse(allowed.isError)
        XCTAssertEqual(base.calls, ["read_it"])

        let all = PolicyFilteredTools(base, policy: .all)
        XCTAssertEqual(all.tools.count, 2)
        let written = await all.call(name: "write_it", argumentsJSON: "{}")
        XCTAssertFalse(written.isError)
    }
}
