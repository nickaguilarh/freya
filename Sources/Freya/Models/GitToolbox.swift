import Foundation

/// Read-only git tools. A project's `repoPaths` come from `ProjectSession`; a raw path can also be
/// given. Used by "daily draft" and "weekly summary" automations.
@MainActor
final class GitToolbox: AIToolProvider {
    static let prefix = "git_"
    static let defaultLimit = 50
    static let maxLimit = 200
    let id = "git"
    let title = "Git"

    let tools: [AIToolSpec]
    private let history: any GitHistoryPort
    private let projects: ProjectSession
    private let now: () -> Date

    init(history: any GitHistoryPort, projects: ProjectSession, now: @escaping () -> Date = { Date() }) {
        self.history = history
        self.projects = projects
        self.now = now
        self.tools = Self.specs()
    }

    func call(name: String, argumentsJSON: String) async -> AIToolResult {
        guard name == Self.prefix + "recent_commits" else {
            return .failure("Unknown tool '\(name)'. Available tools: \(tools.map(\.name).joined(separator: ", ")).")
        }
        do {
            return .ok(try ToolArgs.encode(try await recentCommits(ToolArgs(json: argumentsJSON))))
        } catch let error as ToolArgError {
            return .failure(error.message)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    private func recentCommits(_ args: ToolArgs) async throws -> [String: Any] {
        let paths: [String]
        var projectName: String?
        if let projectID = try args.optionalUUID("project_id") {
            guard let project = projects.project(id: projectID) else {
                throw ToolArgError("No project with id \(projectID.uuidString). Use project_list to see the ids.")
            }
            let repoPaths = projects.effective(project).repoPaths
            guard !repoPaths.isEmpty else { throw ToolArgError("Project '\(project.name)' has no repo_paths. Add them with project_update.") }
            paths = repoPaths
            projectName = project.name
        } else if let path = try args.optionalString("repo_path")?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
            paths = [path]
        } else {
            throw ToolArgError("Give either 'project_id' or 'repo_path'.")
        }
        let since = try Self.parseSince(try args.optionalString("since") ?? "24h", now: now())
        let author = try args.optionalString("author")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let limit = min(max(try args.optionalInt("limit") ?? Self.defaultLimit, 1), Self.maxLimit)

        var repos: [[String: Any]] = []
        for path in paths {
            do {
                let commits = try await history.commits(repoPath: path, since: since, until: nil,
                                                        author: (author?.isEmpty ?? true) ? nil : author, limit: limit)
                repos.append(["repo_path": path, "count": commits.count, "commits": commits.map {
                    ["hash": $0.hash, "author": $0.author, "date": ToolArgs.iso($0.date), "subject": $0.subject]
                }])
            } catch {
                repos.append(["repo_path": path, "error": error.localizedDescription])
            }
        }
        var result: [String: Any] = ["since": ToolArgs.iso(since), "repos": repos]
        if let projectName { result["project"] = projectName }
        return result
    }

    /// `yesterday` (start of yesterday), `<n>h`, `<n>d`, `<n>w`, an ISO-8601 date or date-time.
    static func parseSince(_ text: String, now: Date, calendar: Calendar = .current) throws -> Date {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value == "yesterday" {
            return calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)) ?? now
        }
        if value == "today" { return calendar.startOfDay(for: now) }
        if let unit = value.last, "hdw".contains(unit), let amount = Int(value.dropLast()), (1...3650).contains(amount) {
            let component: Calendar.Component = unit == "h" ? .hour : (unit == "d" ? .day : .weekOfYear)
            return calendar.date(byAdding: component, value: -amount, to: now) ?? now
        }
        if let date = ToolArgs.parseDate(text.trimmingCharacters(in: .whitespacesAndNewlines)) { return date }
        throw ToolArgError("'since' must be an ISO-8601 date (2026-12-01), 'yesterday', 'today', or a duration like 24h, 7d or 2w.")
    }

    private static func specs() -> [AIToolSpec] {
        [ToolArgs.spec(prefix + "recent_commits",
                       "List commits (newest first) of a project's repositories or of one repo path. Read-only.",
                       ["project_id": ToolArgs.prop("string", "Project id (UUID); uses all its repo_paths."),
                        "repo_path": ToolArgs.prop("string", "Absolute path of one git repository (when no project_id)."),
                        "since": ToolArgs.prop("string", "ISO-8601 date, 'yesterday', 'today' or a duration such as 24h, 7d, 2w. Default 24h."),
                        "author": ToolArgs.prop("string", "Only commits whose author matches this text."),
                        "limit": ["type": "integer", "minimum": 1, "maximum": maxLimit, "description": "Max commits per repo. Default \(defaultLimit)."]],
                       [], readOnly: true)]
    }
}
