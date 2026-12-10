import Libsql
import XCTest

/// Automations and projects persistence (schema v6) against a temp local libSQL file. No network.
final class LibsqlAutomationTests: XCTestCase {
    private var directory: URL!
    private var path: URL { directory.appendingPathComponent("freya.db") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("freya-automation-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_700_000_000 + seconds) }

    private func automation(_ title: String, created: TimeInterval) -> Automation {
        Automation(id: UUID(), title: title, schedule: .daily(hour: 17, minute: 30, weekdays: [2, 6]),
                   action: .tool(name: "board_list_boards", argumentsJSON: "{\"a\":1}"),
                   deliveries: [.notification, .slack(channel: "#ops"), .slack(channel: nil), .card(columnID: UUID()), .chat],
                   toolPolicy: .all, projectID: UUID(), isEnabled: true, shortcutName: "daily_digest",
                   lastRunAt: date(5), lastResult: "ok", lastError: "e", createdAt: date(created), updatedAt: date(created + 1))
    }

    func testMigratesAV5DatabaseAddingTheNewTables() async throws {
        let boardID = UUID()
        do {
            let connection = try Database(path.path).connect()
            for sql in [LibsqlSchema.v1, LibsqlSchema.v2, LibsqlSchema.v3, LibsqlSchema.v4, LibsqlSchema.v5] {
                try connection.executeBatch(sql)
            }
            _ = try connection.execute("""
                INSERT INTO boards (id, title, color_hex, position, created_at, updated_at, parent_id)
                VALUES ('\(boardID.uuidString)', 'Old', NULL, 0, '2023-11-14T22:13:20.000Z', '2023-11-14T22:13:20.000Z', NULL)
                """)
            _ = try connection.execute("PRAGMA user_version = 5")
        }
        let store = LibsqlWorkStore(path: path)
        let boards = try await store.boards()
        XCTAssertEqual(boards.map(\.id), [boardID])
        let automations = try await store.automations()
        let projects = try await store.projects()
        XCTAssertTrue(automations.isEmpty)
        XCTAssertTrue(projects.isEmpty)

        let connection = try Database(path.path).connect()
        var version = -1
        for row in try connection.query("PRAGMA user_version") { version = try row.getInt(0) }
        XCTAssertEqual(version, 10)
        var tables: [String] = []
        for row in try connection.query("SELECT name FROM sqlite_master WHERE type = 'table'") { tables.append(try row.getString(0)) }
        XCTAssertTrue(tables.contains("automations") && tables.contains("projects"), "got \(tables)")
    }

    func testAutomationRoundTripsOrderedByCreationAndUpdates() async throws {
        let store = LibsqlWorkStore(path: path)
        let later = automation("later", created: 20)
        let earlier = automation("earlier", created: 10)
        try await store.save(later)
        try await store.save(earlier)
        var loaded = try await store.automations()
        XCTAssertEqual(loaded, [earlier, later])

        var edited = earlier
        edited.schedule = .once(date(99))
        edited.action = .prompt(text: "hi")
        edited.isEnabled = false
        edited.projectID = nil
        edited.shortcutName = nil
        edited.lastRunAt = nil
        edited.lastResult = nil
        edited.lastError = nil
        edited.toolPolicy = .readOnly
        try await store.save(edited)
        loaded = try await store.automations()
        XCTAssertEqual(loaded, [edited, later])

        try await store.deleteAutomation(id: later.id)
        loaded = try await store.automations()
        XCTAssertEqual(loaded.map(\.id), [edited.id])
    }

    func testParametersAndAllowedToolsArePersisted() async throws {
        let store = LibsqlWorkStore(path: path)
        var item = automation("daily", created: 1)
        item.parameters = [AutomationParameter(name: "channel", value: "#rdd-daily", note: "where to post")]
        item.allowedTools = ["slack__slack_read_channel", "slack__slack_send_message"]
        try await store.save(item)
        let loaded = try await store.automations()
        XCTAssertEqual(loaded, [item])
        XCTAssertEqual(loaded.first?.parameters.first?.value, "#rdd-daily")
    }

    func testALegacyReadAndSendPolicyLoadsAsReadOnly() async throws {
        let item = automation("old", created: 1)
        do {
            let store = LibsqlWorkStore(path: path)
            try await store.save(item)
        }
        do {
            let connection = try Database(path.path).connect()
            _ = try connection.execute("UPDATE automations SET tool_policy = 'readAndSend'")
        }
        let loaded = try await LibsqlWorkStore(path: path).automations()
        XCTAssertEqual(loaded.first?.toolPolicy, .readOnly)
    }

    func testProjectRoundTripsOrderedByNameAndUpdates() async throws {
        let store = LibsqlWorkStore(path: path)
        let beta = Project(id: UUID(), name: "beta", repoPaths: ["/a", "/b"], slackChannel: "#beta", boardID: UUID(), notes: "n",
                           createdAt: date(1), updatedAt: date(2))
        let alpha = Project(id: UUID(), name: "Alpha", repoPaths: [], slackChannel: nil, boardID: nil, notes: "",
                            createdAt: date(1), updatedAt: date(2))
        try await store.save(beta)
        try await store.save(alpha)
        var loaded = try await store.projects()
        XCTAssertEqual(loaded, [alpha, beta])

        var edited = alpha
        edited.name = "Zed"
        edited.repoPaths = ["/z"]
        try await store.save(edited)
        loaded = try await store.projects()
        XCTAssertEqual(loaded, [beta, edited])

        try await store.deleteProject(id: beta.id)
        loaded = try await store.projects()
        XCTAssertEqual(loaded, [edited])
    }

    func testSubProjectParentRoundTrips() async throws {
        let store = LibsqlWorkStore(path: path)
        let root = Project(id: UUID(), name: "Root", repoPaths: [], slackChannel: nil, boardID: nil, notes: "",
                           createdAt: date(1), updatedAt: date(2))
        let child = Project(id: UUID(), name: "Child", repoPaths: [], slackChannel: nil, boardID: nil, parentID: root.id, notes: "",
                            createdAt: date(1), updatedAt: date(2))
        try await store.save(root)
        try await store.save(child)
        var loaded = try await store.projects()
        XCTAssertEqual(loaded, [child, root])
        XCTAssertEqual(loaded.first?.parentID, root.id)
        XCTAssertNil(loaded.last?.parentID)

        var moved = child
        moved.parentID = nil
        try await store.save(moved)
        loaded = try await store.projects()
        XCTAssertNil(loaded.first { $0.id == child.id }?.parentID)
    }
}
