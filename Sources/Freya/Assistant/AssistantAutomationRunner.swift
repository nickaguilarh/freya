import Foundation

/// Adapter: runs an automation's prompt through the AI client with the registry's tools, filtered by
/// the automation's `ToolPolicy`. Works whatever the in-app assistant switch says.
@MainActor
final class AssistantAutomationRunner: AutomationRunning {
    private let client: OpenAICompatibleClient
    private let registry: any AIToolRunning
    private let projects: ProjectSession?
    private let now: () -> Date

    init(client: OpenAICompatibleClient, registry: any AIToolRunning, projects: ProjectSession? = nil, now: @escaping () -> Date = { Date() }) {
        self.client = client
        self.registry = registry
        self.projects = projects
        self.now = now
    }

    func run(prompt: String, policy: ToolPolicy, projectID: UUID?) async throws -> String {
        let system = systemPrompt(policy: policy, projectID: projectID)
        return try await client.run(prompt: prompt, system: system, tools: PolicyFilteredTools(registry, policy: policy))
    }

    func run(prompt: String, policy: ToolPolicy, projectID: UUID?, allowedTools: [String]?,
             recorder: AutomationRunRecorder) async throws -> String {
        let system = systemPrompt(policy: policy, projectID: projectID, customTools: allowedTools != nil)
        let filtered = PolicyFilteredTools(registry, policy: policy, allowed: allowedTools)
        let offered = Set(filtered.tools.map(\.name))
        recorder.trace.systemPrompt = system
        recorder.trace.prompt = prompt
        recorder.trace.customTools = allowedTools != nil
        recorder.trace.offeredTools = filtered.tools.map(\.name)
        recorder.trace.hiddenTools = registry.tools.map(\.name).filter { !offered.contains($0) }
        let tracing = TracingTools(filtered, recorder: recorder)
        return try await client.run(prompt: prompt, system: system, tools: ProjectDefaultingTools(tracing, projectID: projectID))
    }

    /// Models often guess the wrong year for Unix timestamps; give the ones tools usually ask for.
    private static func epochLine(_ date: Date) -> String {
        let start = Calendar.current.startOfDay(for: date)
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: start) ?? start
        return "Unix timestamps (seconds): now \(Int(date.timeIntervalSince1970)), start of today \(Int(start.timeIntervalSince1970)), "
            + "start of yesterday \(Int(yesterday.timeIntervalSince1970)). Use these, never guess an epoch."
    }

    private static func policyLine(_ policy: ToolPolicy) -> String {
        switch policy {
        case .readOnly:
            return "Only read-only tools are available."
        case .all:
            return "Tools that change data are available: use them only when the task asks for it."
        }
    }

    func systemPrompt(policy: ToolPolicy, projectID: UUID?, customTools: Bool = false) -> String {
        let date = now()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEEE yyyy-MM-dd HH:mm"
        var lines = [
            "You are running unattended as a scheduled automation. Nobody can answer questions, so do not ask any.",
            "Use the available tools to gather what you need, then produce only the final output, with no preamble.",
            "Current date and time: \(formatter.string(from: date)) (time zone \(TimeZone.current.identifier)).",
            Self.epochLine(date), "Pass search keywords as plain words, without quotes or # signs, and prefer a channel id once you know it. "
                + "When you have enough, write the final text.",
            customTools ? "The tools available were chosen by the user for this automation: use only those." : Self.policyLine(policy)
        ]
        if let projectID, let project = projects?.project(id: projectID) {
            let path = projects?.path(of: project.id) ?? project.name
            if project.parentID != nil {
                let parents = path.components(separatedBy: " › ").dropLast().joined(separator: " › ")
                lines.append("Project: \(project.name) (inside \(parents); id \(project.id.uuidString)).")
            } else {
                lines.append("Project: \(project.name) (id \(project.id.uuidString)).")
            }
            let eff = projects?.effective(project) ?? project
            if !eff.repoPaths.isEmpty { lines.append("Repositories: \(eff.repoPaths.joined(separator: ", ")).") }
            if let channel = eff.slackChannel { lines.append("Slack channel: \(channel).") }
            if let board = eff.boardID { lines.append("Board id: \(board.uuidString).") }
            if !project.notes.isEmpty { lines.append("Project notes: \(project.notes)") }
        }
        return lines.joined(separator: "\n")
    }
}
