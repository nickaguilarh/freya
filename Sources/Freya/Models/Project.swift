import Foundation

/// A project: the place where per-project configuration lives (repo paths, Slack channel, board).
/// Automations and AI tools use it as context ("commits done in IDBi", "post to the IDBi channel").
struct Project: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    /// Absolute paths of the git repositories of this project.
    var repoPaths: [String]
    /// `#channel` or id used for this project's Slack deliveries; `nil` uses the global one.
    var slackChannel: String?
    /// The board (or parent board) that tracks the project.
    var boardID: UUID?
    /// The project this one lives in (sub-project). Empty repos, channel and board are inherited from the nearest ancestor.
    var parentID: UUID?
    var notes: String
    var createdAt: Date
    var updatedAt: Date
}

/// Port: persistence of projects. `save` is an upsert by `id`.
protocol ProjectStore: AnyObject, Sendable {
    /// Ordered by `name`.
    func projects() async throws -> [Project]
    func save(_ project: Project) async throws
    func deleteProject(id: UUID) async throws
}

/// In-memory fake for tests and `--debug-*` runs.
final class InMemoryProjectStore: ProjectStore, @unchecked Sendable {
    private let lock = NSLock()
    private var byID: [UUID: Project] = [:]

    init() {}

    func projects() async throws -> [Project] {
        lock.lock()
        defer { lock.unlock() }
        return byID.values.sorted { ($0.name.lowercased(), $0.id.uuidString) < ($1.name.lowercased(), $1.id.uuidString) }
    }

    func save(_ project: Project) async throws {
        lock.lock()
        defer { lock.unlock() }
        byID[project.id] = project
    }

    func deleteProject(id: UUID) async throws {
        lock.lock()
        defer { lock.unlock() }
        byID[id] = nil
    }
}
