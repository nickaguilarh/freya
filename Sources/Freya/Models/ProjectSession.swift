import Foundation
import Observation

/// Use cases of projects: list, add, edit and delete. Local state is updated first and then persisted;
/// if the store fails, `errorMessage` is set and the state is re-read from the store.
@Observable
@MainActor
final class ProjectSession {
    private(set) var projects: [Project] = []
    private(set) var isLoaded = false
    private(set) var errorMessage: String?

    @ObservationIgnored private let store: any ProjectStore
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let makeID: () -> UUID

    init(store: any ProjectStore, now: @escaping () -> Date = Date.init, makeID: @escaping () -> UUID = UUID.init) {
        self.store = store
        self.now = now
        self.makeID = makeID
    }

    func load() async {
        do {
            projects = sorted(try await store.projects())
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoaded = true
    }

    func project(id: UUID) -> Project? { projects.first { $0.id == id } }

    /// A new project with a fresh id. It is not saved until `add`.
    func draft(name: String) -> Project {
        let date = now()
        return Project(id: makeID(), name: name.trimmingCharacters(in: .whitespacesAndNewlines), repoPaths: [],
                       slackChannel: nil, boardID: nil, notes: "", createdAt: date, updatedAt: date)
    }

    func add(_ project: Project) async {
        guard var clean = normalised(project) else { return }
        if let parent = clean.parentID, !projects.contains(where: { $0.id == parent }) || parent == clean.id { clean.parentID = nil }
        guard !projects.contains(where: { $0.id == clean.id }) else {
            await update(clean)
            return
        }
        clean.updatedAt = now()
        projects = sorted(projects + [clean])
        await persist { try await $0.save(clean) }
    }

    func update(_ project: Project) async {
        guard var clean = normalised(project), let index = projects.firstIndex(where: { $0.id == clean.id }) else { return }
        if let parent = clean.parentID {
            if parent == clean.id || descendantIDs(of: clean.id).contains(parent) { return }
            if !projects.contains(where: { $0.id == parent }) { clean.parentID = nil }
        }
        clean.createdAt = projects[index].createdAt
        clean.updatedAt = now()
        projects[index] = clean
        projects = sorted(projects)
        await persist { try await $0.save(clean) }
    }

    func delete(id: UUID) async {
        guard projects.contains(where: { $0.id == id }) else { return }
        let parent = projects.first { $0.id == id }?.parentID
        var moved: [Project] = []
        let date = now()
        for index in projects.indices where projects[index].parentID == id {
            projects[index].parentID = parent
            projects[index].updatedAt = date
            moved.append(projects[index])
        }
        projects.removeAll { $0.id == id }
        await persist {
            for child in moved { try await $0.save(child) }
            try await $0.deleteProject(id: id)
        }
    }

    // MARK: - Hierarchy

    /// "Parent › Child", root first. Empty for an unknown id.
    func path(of id: UUID) -> String {
        var names: [String] = []
        var seen = Set<UUID>()
        var current = project(id: id)
        while let item = current, seen.insert(item.id).inserted {
            names.insert(item.name, at: 0)
            current = item.parentID.flatMap { project(id: $0) }
        }
        return names.joined(separator: " › ")
    }

    /// Depth-first, parents before children, siblings by name. Orphans are roots.
    var tree: [(project: Project, depth: Int)] {
        let ids = Set(projects.map(\.id))
        var children: [UUID?: [Project]] = [:]
        for item in projects {
            let key: UUID? = item.parentID.flatMap { ids.contains($0) && $0 != item.id ? $0 : nil }
            children[key, default: []].append(item)
        }
        func ordered(_ list: [Project]) -> [Project] {
            list.sorted { ($0.name.lowercased(), $0.id.uuidString) < ($1.name.lowercased(), $1.id.uuidString) }
        }
        var result: [(project: Project, depth: Int)] = []
        var visited = Set<UUID>()
        func walk(_ key: UUID?, _ depth: Int) {
            for item in ordered(children[key] ?? []) where visited.insert(item.id).inserted {
                result.append((item, depth))
                walk(item.id, depth + 1)
            }
        }
        walk(nil, 0)
        return result
    }

    /// Every project below `id` (children, grandchildren, ...), without `id` itself.
    func descendantIDs(of id: UUID) -> Set<UUID> {
        var result = Set<UUID>()
        var queue = [id]
        while let next = queue.popLast() {
            for child in projects where child.parentID == next && child.id != id && result.insert(child.id).inserted {
                queue.append(child.id)
            }
        }
        return result
    }

    /// A copy where empty repos, channel and board are filled from the nearest ancestor that has them.
    func effective(_ project: Project) -> Project {
        var result = project
        var seen: Set<UUID> = [project.id]
        var current = project.parentID.flatMap { self.project(id: $0) }
        while let ancestor = current, seen.insert(ancestor.id).inserted {
            if result.repoPaths.isEmpty { result.repoPaths = ancestor.repoPaths }
            if result.slackChannel?.isEmpty ?? true { result.slackChannel = ancestor.slackChannel?.isEmpty == false ? ancestor.slackChannel : nil }
            if result.boardID == nil { result.boardID = ancestor.boardID }
            current = ancestor.parentID.flatMap { self.project(id: $0) }
        }
        return result
    }

    // MARK: - Helpers

    private func normalised(_ project: Project) -> Project? {
        let name = project.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        var clean = project
        clean.name = name
        var seen = Set<String>()
        clean.repoPaths = project.repoPaths
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        clean.slackChannel = project.slackChannel?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        return clean
    }

    private func sorted(_ list: [Project]) -> [Project] {
        list.sorted { ($0.name.lowercased(), $0.id.uuidString) < ($1.name.lowercased(), $1.id.uuidString) }
    }

    private func persist(_ work: (any ProjectStore) async throws -> Void) async {
        do {
            try await work(store)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            if let stored = try? await store.projects() { projects = sorted(stored) }
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
