import Foundation

/// The project tools of the AI: list, read, create, edit and delete projects (repo paths, Slack
/// channel, board). Everything goes through `ProjectSession`.
@MainActor
final class ProjectToolbox: AIToolProvider {
    static let prefix = "project_"
    let id = "projects"
    let title = "Projects"

    let tools: [AIToolSpec]
    private let session: ProjectSession

    init(session: ProjectSession) {
        self.session = session
        self.tools = Self.specs()
    }

    func call(name: String, argumentsJSON: String) async -> AIToolResult {
        guard name.hasPrefix(Self.prefix), tools.contains(where: { $0.name == name }) else {
            return .failure("Unknown tool '\(name)'. Available tools: \(tools.map(\.name).joined(separator: ", ")).")
        }
        do {
            let args = try ToolArgs(json: argumentsJSON)
            switch String(name.dropFirst(Self.prefix.count)) {
            case "list": return .ok(try ToolArgs.encode(["projects": session.projects.map(json)]))
            case "get": return .ok(try ToolArgs.encode(json(try existing(args))))
            case "create": return try await create(args)
            case "update": return try await update(args)
            case "delete":
                let project = try existing(args)
                await session.delete(id: project.id)
                return .ok(try ToolArgs.encode(["deleted": project.id.uuidString, "name": project.name]))
            default: return .failure("Unknown tool '\(name)'.")
            }
        } catch let error as ToolArgError {
            return .failure(error.message)
        } catch {
            return .failure("Unexpected error: \(error.localizedDescription)")
        }
    }

    private func create(_ args: ToolArgs) async throws -> AIToolResult {
        let name = try args.string("name", trimmed: true, nonEmpty: true)
        var project = session.draft(name: name)
        project.name = name
        if let paths = try Self.repoPaths(args) { project.repoPaths = paths }
        project.slackChannel = try Self.channel(args) ?? nil
        project.boardID = try args.optionalUUID("board_id")
        project.parentID = try parent(args, for: project.id)
        project.notes = try args.optionalString("notes") ?? project.notes
        await session.add(project)
        return .ok(try ToolArgs.encode(json(session.project(id: project.id) ?? project)))
    }

    private func update(_ args: ToolArgs) async throws -> AIToolResult {
        var project = try existing(args)
        if let name = try args.optionalString("name")?.trimmingCharacters(in: .whitespacesAndNewlines) {
            if name.isEmpty { throw ToolArgError("'name' must not be empty.") }
            project.name = name
        }
        if let paths = try Self.repoPaths(args) { project.repoPaths = paths }
        if let channel = try Self.channel(args) { project.slackChannel = channel }
        if args.hasKey("board_id") { project.boardID = try args.optionalUUID("board_id") }
        if args.hasKey("parent_id") { project.parentID = try parent(args, for: project.id) }
        if let notes = try args.optionalString("notes") { project.notes = notes }
        await session.update(project)
        return .ok(try ToolArgs.encode(json(session.project(id: project.id) ?? project)))
    }

    /// The `parent_id` argument; `nil` when null or absent. Rejects unknown ids and cycles.
    private func parent(_ args: ToolArgs, for id: UUID) throws -> UUID? {
        guard let parentID = try args.optionalUUID("parent_id") else { return nil }
        guard session.project(id: parentID) != nil else {
            throw ToolArgError("No project with id \(parentID.uuidString) for 'parent_id'. Use project_list to see the ids.")
        }
        if parentID == id || session.descendantIDs(of: id).contains(parentID) {
            throw ToolArgError("'parent_id' would make the project its own ancestor.")
        }
        return parentID
    }

    private func existing(_ args: ToolArgs) throws -> Project {
        let id = try args.uuid("project_id")
        guard let project = session.project(id: id) else {
            throw ToolArgError("No project with id \(id.uuidString). Use project_list to see the ids.")
        }
        return project
    }

    private static func repoPaths(_ args: ToolArgs) throws -> [String]? {
        guard let paths = try args.optionalStrings("repo_paths") else { return nil }
        for path in paths where !path.hasPrefix("/") {
            throw ToolArgError("repo_paths must be absolute paths (starting with /): '\(path)'.")
        }
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }
    }

    /// `nil` when absent; `.some(nil)` clears the channel (null or empty).
    private static func channel(_ args: ToolArgs) throws -> String?? {
        guard args.hasKey("slack_channel") else { return nil }
        let text = try args.optionalString("slack_channel")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return .some(text.isEmpty ? nil : text)
    }

    private func json(_ project: Project) -> [String: Any] {
        [
            "id": project.id.uuidString,
            "name": project.name,
            "repo_paths": project.repoPaths,
            "slack_channel": project.slackChannel.map { $0 as Any } ?? NSNull(),
            "board_id": project.boardID.map { $0.uuidString as Any } ?? NSNull(),
            "parent_id": project.parentID.map { $0.uuidString as Any } ?? NSNull(),
            "path": session.path(of: project.id),
            "notes": project.notes
        ]
    }

    private static func specs() -> [AIToolSpec] {
        let id = ["project_id": ToolArgs.prop("string", "Project id (UUID string). See project_list.")]
        let fields: [String: [String: Any]] = [
            "name": ToolArgs.prop("string", "Project name."),
            "repo_paths": ["type": "array", "items": ["type": "string"], "description": "Absolute paths of the project's git repositories."],
            "slack_channel": ToolArgs.prop("string", "#channel or id for this project's Slack deliveries. Null or empty clears it."),
            "board_id": ToolArgs.prop("string", "Board id (UUID) that tracks the project. Null clears it."),
            "parent_id": ToolArgs.prop("string", "Parent project id (UUID) to nest this project under. Null clears it on update."),
            "notes": ToolArgs.prop("string", "Free-text notes.")
        ]
        func spec(_ name: String, _ text: String, _ props: [String: [String: Any]], _ required: [String], readOnly: Bool = false) -> AIToolSpec {
            ToolArgs.spec(prefix + name, text, props, required, readOnly: readOnly)
        }
        return [
            spec("list", "List all projects with their repo paths, Slack channel and board.", [:], [], readOnly: true),
            spec("get", "Get one project.", id, ["project_id"], readOnly: true),
            spec("create", "Create a project.", fields, ["name"]),
            spec("update", "Edit a project. Only the given fields change.", id.merging(fields) { $1 }, ["project_id"]),
            spec("delete", "Permanently delete a project (its automations keep running without project context).", id, ["project_id"])
        ]
    }
}
