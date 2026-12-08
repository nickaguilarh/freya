import Libsql
import XCTest

/// Runs the real libSQL adapter against a temp local file. No network, no Turso.
final class LibsqlWorkStoreTests: XCTestCase {
    private var directory: URL!
    private var path: URL { directory.appendingPathComponent("nested/freya.db") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("freya-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_700_000_000 + seconds) }

    private func makeTask(_ title: String, priority: Int = 0, created: TimeInterval = 0) -> TaskItem {
        TaskItem(id: UUID(), title: title, notes: "n", status: .todo, priority: priority, dueDate: nil,
                 createdAt: date(created), updatedAt: date(created))
    }

    func testMigrationCreatesTablesAndSetsUserVersion() async throws {
        try await LibsqlWorkStore(path: path).checkConnection()

        let connection = try Database(path.path).connect()
        var version = -1
        for row in try connection.query("PRAGMA user_version") { version = try row.getInt(0) }
        XCTAssertEqual(version, LibsqlWorkStore.schemaVersion)

        var tables: [String] = []
        for row in try connection.query("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name") {
            tables.append(try row.getString(0))
        }
        XCTAssertTrue(["cron_jobs", "tasks", "work_entries"].allSatisfy(tables.contains), "got \(tables)")
    }

    func testReopeningKeepsDataAndDoesNotRemigrate() async throws {
        let task = makeTask("persist me")
        try await LibsqlWorkStore(path: path).save(task)
        let reopened = try await LibsqlWorkStore(path: path).tasks()
        XCTAssertEqual(reopened, [task])
    }

    func testRefusesADatabaseFromANewerApp() async throws {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        let connection = try Database(path.path).connect()
        _ = try connection.execute("PRAGMA user_version = 99")
        do {
            try await LibsqlWorkStore(path: path).checkConnection()
            XCTFail("expected a schema version error")
        } catch {
            XCTAssertTrue("\(error)".contains("v99"))
        }
    }

    func testTaskCRUDUpsertAndOrdering() async throws {
        let store = LibsqlWorkStore(path: path)
        var low = makeTask("low", priority: 1, created: 0)
        let high = TaskItem(id: UUID(), title: "high", notes: "", status: .doing, priority: 5, dueDate: date(86_400),
                            createdAt: date(10), updatedAt: date(10))
        try await store.save(low)
        try await store.save(high)
        let loaded = try await store.tasks()
        XCTAssertEqual(loaded, [high, low], "highest priority first, nil and non-nil due dates round-trip")

        low.status = .done
        low.dueDate = date(5)
        low.updatedAt = date(20)
        try await store.save(low)
        let updated = try await store.tasks()
        XCTAssertEqual(updated.count, 2, "save is an upsert")
        XCTAssertEqual(updated.last, low)

        try await store.deleteTask(id: high.id)
        let remaining = try await store.tasks()
        XCTAssertEqual(remaining, [low])
    }

    func testWorkEntryCRUDNewestFirst() async throws {
        let store = LibsqlWorkStore(path: path)
        let older = WorkEntry(id: UUID(), startedAt: date(0), endedAt: date(3600), project: "Freya", summary: "storage",
                              createdAt: date(0), updatedAt: date(3600))
        var running = WorkEntry(id: UUID(), startedAt: date(7200), endedAt: nil, project: "Ops", summary: "it's \"quoted\"; DROP TABLE tasks",
                                createdAt: date(7200), updatedAt: date(7200))
        try await store.save(older)
        try await store.save(running)
        let loaded = try await store.workEntries()
        XCTAssertEqual(loaded, [running, older])

        running.endedAt = date(9000)
        try await store.save(running)
        let updated = try await store.workEntries()
        XCTAssertEqual(updated.first?.endedAt, date(9000))

        try await store.deleteWorkEntry(id: older.id)
        let remaining = try await store.workEntries()
        XCTAssertEqual(remaining, [running])
    }

    func testCronJobCRUDKeepsActionKindAndPayload() async throws {
        let store = LibsqlWorkStore(path: path)
        let reminder = CronJob(id: UUID(), name: "stand up", expression: "0 9 * * 1-5", action: .reminder("Daily"),
                               enabled: true, lastRunAt: nil, createdAt: date(0), updatedAt: date(0))
        var prompt = CronJob(id: UUID(), name: "report", expression: "0 17 * * 5", action: .llmPrompt("Summarize my week"),
                             enabled: false, lastRunAt: date(100), createdAt: date(1), updatedAt: date(1))
        try await store.save(reminder)
        try await store.save(prompt)
        let loaded = try await store.cronJobs()
        XCTAssertEqual(loaded, [reminder, prompt], "oldest first")

        prompt.enabled = true
        prompt.action = .reminder("now a reminder")
        try await store.save(prompt)
        let updated = try await store.cronJobs()
        XCTAssertEqual(updated.last, prompt)

        try await store.deleteCronJob(id: reminder.id)
        let remaining = try await store.cronJobs()
        XCTAssertEqual(remaining, [prompt])
    }

    func testCheckConnectionWithoutRemoteSucceedsLocally() async throws {
        try await LibsqlWorkStore(path: path, remote: nil).checkConnection()
        try await LibsqlWorkStore(path: path, remote: (url: "", authToken: "")).checkConnection()
    }
}
