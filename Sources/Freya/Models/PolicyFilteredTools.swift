import Foundation

/// Wraps a tool set for an unattended run. With `readOnly` only tools whose spec says `readOnly` are
/// listed and callable; `all` passes everything through.
@MainActor
final class PolicyFilteredTools: AIToolRunning {
    private let base: any AIToolRunning
    private let policy: ToolPolicy
    /// An explicit list of tool names that replaces the policy (the user picked them one by one).
    private let allowed: Set<String>?

    init(_ base: any AIToolRunning, policy: ToolPolicy, allowed: [String]? = nil) {
        self.base = base
        self.policy = policy
        self.allowed = allowed.map(Set.init)
    }

    var tools: [AIToolSpec] {
        if let allowed { return base.tools.filter { allowed.contains($0.name) } }
        return switch policy {
        case .all: base.tools
        case .readOnly: base.tools.filter(\.readOnly)
        }
    }

    func call(name: String, argumentsJSON: String) async -> AIToolResult {
        guard allowed != nil || policy != .all else { return await base.call(name: name, argumentsJSON: argumentsJSON) }
        guard tools.contains(where: { $0.name == name }) else {
            let mode = allowed != nil ? "your selection" : "read-only"
            return .failure("Tool '\(name)' is not allowed in this unattended run (\(mode)). "
                            + "Allowed tools: \(tools.map(\.name).joined(separator: ", ")).")
        }
        return await base.call(name: name, argumentsJSON: argumentsJSON)
    }
}

/// A fixed list of tool specs with no behavior, to ask a policy "which of these would be offered?".
@MainActor
final class ToolListOnly: AIToolRunning {
    let tools: [AIToolSpec]

    init(_ tools: [AIToolSpec]) { self.tools = tools }

    func call(name: String, argumentsJSON: String) async -> AIToolResult { .failure("Not runnable.") }
}

/// Fills in the automation's project for read-only tools that take a `project_id` (git, project_get) when the
/// model gave neither a `project_id` nor a `repo_path`. Write tools are never touched.
@MainActor
final class ProjectDefaultingTools: AIToolRunning {
    private let base: any AIToolRunning
    private let projectID: UUID?

    init(_ base: any AIToolRunning, projectID: UUID?) {
        self.base = base
        self.projectID = projectID
    }

    var tools: [AIToolSpec] { base.tools }

    func call(name: String, argumentsJSON: String) async -> AIToolResult {
        if let filled = withProject(name: name, argumentsJSON: argumentsJSON) {
            return await base.call(name: name, argumentsJSON: filled)
        }
        return await base.call(name: name, argumentsJSON: argumentsJSON)
    }

    /// The arguments with `project_id` added, or nil when nothing needs to be filled in.
    private func withProject(name: String, argumentsJSON: String) -> String? {
        guard let projectID, let spec = base.tools.first(where: { $0.name == name }), spec.readOnly,
              spec.inputSchemaJSON.contains("\"project_id\"") else { return nil }
        let trimmed = argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = trimmed.isEmpty ? [:] : (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any]
        guard var object = parsed, object["project_id"] == nil, object["repo_path"] == nil else { return nil }
        object["project_id"] = projectID.uuidString
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
