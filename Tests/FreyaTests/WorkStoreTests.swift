import XCTest

final class WorkStoreTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func entry(_ offset: TimeInterval, project: String = "p", summary: String = "s") -> WorkEntry {
        let date = base.addingTimeInterval(offset)
        return WorkEntry(id: UUID(), startedAt: date, endedAt: nil, project: project, summary: summary, createdAt: date, updatedAt: date)
    }

    private func task(_ title: String, priority: Int, created: TimeInterval) -> TaskItem {
        let date = base.addingTimeInterval(created)
        return TaskItem(id: UUID(), title: title, notes: "", status: .todo, priority: priority, dueDate: nil, createdAt: date, updatedAt: date)
    }

    private func job(_ name: String, created: TimeInterval, action: CronAction = .reminder("x")) -> CronJob {
        let date = base.addingTimeInterval(created)
        return CronJob(id: UUID(), name: name, expression: "0 9 * * *", action: action, enabled: true, lastRunAt: nil, createdAt: date, updatedAt: date)
    }

    func testWorkEntryUpsertAndDelete() async throws {
        let store = InMemoryWorkStore()
        var first = entry(0)
        try await store.save(first)
        first.summary = "changed"
        first.endedAt = base.addingTimeInterval(60)
        try await store.save(first)
        var all = try await store.workEntries()
        XCTAssertEqual(all, [first])
        try await store.deleteWorkEntry(id: first.id)
        try await store.deleteWorkEntry(id: first.id)
        all = try await store.workEntries()
        XCTAssertTrue(all.isEmpty)
    }

    func testWorkEntriesNewestFirst() async throws {
        let store = InMemoryWorkStore()
        let old = entry(0), mid = entry(10), new = entry(20)
        for item in [mid, old, new] { try await store.save(item) }
        let all = try await store.workEntries()
        XCTAssertEqual(all.map(\.id), [new.id, mid.id, old.id])
    }

    func testTaskUpsertAndDelete() async throws {
        let store = InMemoryWorkStore()
        var item = task("a", priority: 1, created: 0)
        try await store.save(item)
        item.status = .done
        item.dueDate = base
        try await store.save(item)
        var all = try await store.tasks()
        XCTAssertEqual(all, [item])
        try await store.deleteTask(id: item.id)
        all = try await store.tasks()
        XCTAssertTrue(all.isEmpty)
    }

    func testTasksOrderedByPriorityThenCreation() async throws {
        let store = InMemoryWorkStore()
        let low = task("low", priority: 1, created: 0)
        let highOld = task("highOld", priority: 5, created: 1)
        let highNew = task("highNew", priority: 5, created: 2)
        for item in [highNew, low, highOld] { try await store.save(item) }
        let all = try await store.tasks()
        XCTAssertEqual(all.map(\.title), ["highOld", "highNew", "low"])
    }

    func testCronJobUpsertDeleteAndOrdering() async throws {
        let store = InMemoryWorkStore()
        let second = job("second", created: 10, action: .llmPrompt("hi"))
        var first = job("first", created: 0)
        try await store.save(second)
        try await store.save(first)
        first.enabled = false
        first.lastRunAt = base
        try await store.save(first)
        var all = try await store.cronJobs()
        XCTAssertEqual(all, [first, second])
        try await store.deleteCronJob(id: first.id)
        all = try await store.cronJobs()
        XCTAssertEqual(all, [second])
    }

    func testCheckConnectionSucceeds() async throws {
        try await InMemoryWorkStore().checkConnection()
    }

    func testCronActionRoundTrip() throws {
        for action in [CronAction.reminder("drink water"), .llmPrompt("summarize my day")] {
            let data = try JSONEncoder().encode(action)
            XCTAssertEqual(try JSONDecoder().decode(CronAction.self, from: data), action)
            XCTAssertEqual(CronAction(kind: action.kind, payload: action.payload), action)
        }
        XCTAssertNil(CronAction(kind: "bogus", payload: ""))
        XCTAssertThrowsError(try JSONDecoder().decode(CronAction.self, from: Data(#"{"kind":"bogus","payload":"x"}"#.utf8)))
    }

    func testCronJobCodableRoundTrip() throws {
        let original = job("j", created: 0, action: .llmPrompt("p"))
        let data = try JSONEncoder().encode(original)
        XCTAssertEqual(try JSONDecoder().decode(CronJob.self, from: data), original)
    }
}
