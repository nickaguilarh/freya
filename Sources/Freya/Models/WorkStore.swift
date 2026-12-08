import Foundation

/// A block of time spent on a project. `endedAt == nil` means it is still running.
struct WorkEntry: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var startedAt: Date
    var endedAt: Date?
    var project: String
    var summary: String
    var createdAt: Date
    var updatedAt: Date
}

enum TaskStatus: String, Codable, Sendable {
    case todo, doing, done
}

struct TaskItem: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var title: String
    var notes: String
    var status: TaskStatus
    var priority: Int
    var dueDate: Date?
    var createdAt: Date
    var updatedAt: Date
}

/// What a cron job does when it fires. Stored as `action_kind` plus a text payload.
enum CronAction: Equatable, Codable, Sendable {
    case reminder(String)
    case llmPrompt(String)

    /// Value for the `action_kind` column.
    var kind: String {
        switch self {
        case .reminder: return "reminder"
        case .llmPrompt: return "llmPrompt"
        }
    }

    /// Value for the `payload` column.
    var payload: String {
        switch self {
        case .reminder(let text), .llmPrompt(let text): return text
        }
    }

    /// Rebuilds an action from its stored columns; `nil` for an unknown kind.
    init?(kind: String, payload: String) {
        switch kind {
        case "reminder": self = .reminder(payload)
        case "llmPrompt": self = .llmPrompt(payload)
        default: return nil
        }
    }

    private enum CodingKeys: String, CodingKey { case kind, payload }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        let payload = try container.decode(String.self, forKey: .payload)
        guard let action = CronAction(kind: kind, payload: payload) else {
            throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "Unknown cron action kind: \(kind)")
        }
        self = action
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encode(payload, forKey: .payload)
    }
}

struct CronJob: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var expression: String
    var action: CronAction
    var enabled: Bool
    var lastRunAt: Date?
    var createdAt: Date
    var updatedAt: Date
}

/// Where work entries, tasks and cron jobs are persisted. `save` is an upsert by `id`.
protocol WorkStore: AnyObject, Sendable {
    /// Newest `startedAt` first.
    func workEntries() async throws -> [WorkEntry]
    func save(_ entry: WorkEntry) async throws
    func deleteWorkEntry(id: UUID) async throws

    /// Highest `priority` first, then oldest `createdAt`.
    func tasks() async throws -> [TaskItem]
    func save(_ task: TaskItem) async throws
    func deleteTask(id: UUID) async throws

    /// Oldest `createdAt` first.
    func cronJobs() async throws -> [CronJob]
    func save(_ job: CronJob) async throws
    func deleteCronJob(id: UUID) async throws

    /// Opens and migrates the store; if a remote is configured, syncs. Throws on failure.
    func checkConnection() async throws
}

/// In-memory store for tests and for `--debug-*` runs, which must not touch real user data.
final class InMemoryWorkStore: WorkStore, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [UUID: WorkEntry] = [:]
    private var taskItems: [UUID: TaskItem] = [:]
    private var jobs: [UUID: CronJob] = [:]

    init() {}

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func workEntries() async throws -> [WorkEntry] {
        locked { entries.values.sorted { ($0.startedAt, $0.id.uuidString) > ($1.startedAt, $1.id.uuidString) } }
    }

    func save(_ entry: WorkEntry) async throws { locked { entries[entry.id] = entry } }
    func deleteWorkEntry(id: UUID) async throws { locked { entries[id] = nil } }

    func tasks() async throws -> [TaskItem] {
        locked {
            taskItems.values.sorted {
                if $0.priority != $1.priority { return $0.priority > $1.priority }
                if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                return $0.id.uuidString < $1.id.uuidString
            }
        }
    }

    func save(_ task: TaskItem) async throws { locked { taskItems[task.id] = task } }
    func deleteTask(id: UUID) async throws { locked { taskItems[id] = nil } }

    func cronJobs() async throws -> [CronJob] {
        locked { jobs.values.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) } }
    }

    func save(_ job: CronJob) async throws { locked { jobs[job.id] = job } }
    func deleteCronJob(id: UUID) async throws { locked { jobs[id] = nil } }

    func checkConnection() async throws {}
}
