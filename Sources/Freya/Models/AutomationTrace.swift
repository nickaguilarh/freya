import Foundation

/// What happened during one automation run: the instructions, the tools offered and hidden by the policy,
/// every tool call with its result, and the outcome. Kept in memory so a run can be inspected and continued
/// in the chat ("why did it not find the thread?").
struct AutomationRunTrace: Equatable, Sendable {
    struct Step: Equatable, Sendable {
        var name: String
        var argumentsJSON: String
        var result: String
        var isError: Bool
        /// The tool was not offered to this run (read-only policy or unknown name).
        var blocked: Bool
    }

    var title: String
    var startedAt: Date
    var policy: ToolPolicy
    var systemPrompt = ""
    var prompt = ""
    var offeredTools: [String] = []
    /// Registered tools the policy kept out of this run. The usual reason a run "cannot find" something.
    var hiddenTools: [String] = []
    /// True when the user picked the tools one by one instead of using a policy.
    var customTools = false
    var steps: [Step] = []
    var finalText: String?
    var error: String?

    /// Readable text for the details sheet and for copying.
    func report(maxResult: Int = 2000) -> String {
        var lines = ["# \(title)", "Started: \(startedAt.formatted(date: .abbreviated, time: .standard))",
                     "Tools: \(customTools ? "chosen one by one" : Self.policyName(policy))", ""]
        lines += ["## Instructions", prompt.isEmpty ? "(none)" : prompt, ""]
        lines += ["## Tools offered (\(offeredTools.count))", offeredTools.isEmpty ? "none" : offeredTools.joined(separator: ", "), ""]
        if !hiddenTools.isEmpty {
            lines += ["## \(customTools ? "Not in the selected tools" : "Hidden by the \(Self.policyName(policy)) policy") (\(hiddenTools.count))",
                      hiddenTools.joined(separator: ", "), ""]
        }
        lines.append("## Tool calls (\(steps.count))")
        if steps.isEmpty { lines.append("The model did not call any tool.") }
        for (index, step) in steps.enumerated() {
            let flag = step.blocked ? " [NOT AVAILABLE]" : (step.isError ? " [ERROR]" : "")
            lines.append("\(index + 1). \(step.name)\(flag)")
            lines.append("   args: \(Self.clip(step.argumentsJSON, 600))")
            lines.append("   result: \(Self.clip(step.result, maxResult))")
        }
        lines.append("")
        if let error { lines += ["## Error", error] }
        if let finalText { lines += ["## Result", finalText] }
        return lines.joined(separator: "\n")
    }

    /// A compact version for the chat model, so follow-up questions know how the answer was produced.
    /// Saved with the chat message so follow-ups know how the answer was produced, and shown in the history.
    /// Sections start with `## ` (the history view reads them); line breaks are kept so it stays readable.
    func chatContext(limit: Int = 40_000) -> String {
        var parts = ["Context of the automation run \"\(title)\" (not shown to the user)."]
        parts.append("## Instructions\n\(prompt)")
        parts.append("## Tools offered (\(offeredTools.count))\n\(offeredTools.isEmpty ? "none" : offeredTools.joined(separator: "\n"))")
        if !hiddenTools.isEmpty { parts.append("## Not available (\(hiddenTools.count))\n\(hiddenTools.joined(separator: "\n"))") }
        if steps.isEmpty {
            parts.append("## Tool calls (0)\nIt called no tools.")
        } else {
            let calls = steps.enumerated().map { index, step -> String in
                let flag = step.blocked ? " [not available]" : (step.isError ? " [error]" : "")
                return "\(index + 1). \(step.name)\(flag)\n   args: \(Self.clip(step.argumentsJSON, 300))\n   result: \(Self.clip(step.result, 700))"
            }
            parts.append("## Tool calls (\(steps.count))\n" + calls.joined(separator: "\n"))
        }
        if let error { parts.append("## Failure\n\(error)") }
        let text = parts.joined(separator: "\n\n")
        return text.count > limit ? String(text.prefix(limit)) + "…" : text
    }

    /// The tool calls of a normal chat reply, in the same `## ` sections the history view renders.
    static func toolCallsContext(_ steps: [Step], note: String? = nil, limit: Int = 80_000) -> String? {
        guard !steps.isEmpty || note != nil else { return nil }
        let calls = steps.enumerated().map { index, step -> String in
            let flag = step.isError ? " [error]" : ""
            return "\(index + 1). \(step.name)\(flag)\n   args: \(clip(step.argumentsJSON, 2_000))\n   result: \(clip(step.result, 8_000))"
        }
        var text = "Tools the assistant used for this reply (not shown to the user)."
        if let note { text += "\n\n## Notes\n\(note)" }
        text += "\n\n## Tool calls (\(steps.count))\n" + (steps.isEmpty ? "None." : calls.joined(separator: "\n"))
        return text.count > limit ? String(text.prefix(limit)) + "…" : text
    }

    static func policyName(_ policy: ToolPolicy) -> String {
        switch policy {
        case .readOnly: "read-only"
        case .all: "all tools"
        }
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
    }
}

/// Filled in by the runner while a run goes on; the session keeps the finished trace.
@MainActor
final class AutomationRunRecorder {
    var trace: AutomationRunTrace

    init(title: String, startedAt: Date, policy: ToolPolicy) {
        trace = AutomationRunTrace(title: title, startedAt: startedAt, policy: policy)
    }
}

/// Wraps the tool set of a run and records every call.
@MainActor
final class TracingTools: AIToolRunning {
    private let base: any AIToolRunning
    private let recorder: AutomationRunRecorder

    init(_ base: any AIToolRunning, recorder: AutomationRunRecorder) {
        self.base = base
        self.recorder = recorder
    }

    var tools: [AIToolSpec] { base.tools }

    func call(name: String, argumentsJSON: String) async -> AIToolResult {
        let offered = base.tools.contains { $0.name == name }
        let result = await base.call(name: name, argumentsJSON: argumentsJSON)
        recorder.trace.steps.append(.init(name: name, argumentsJSON: argumentsJSON, result: result.text,
                                          isError: result.isError, blocked: !offered))
        return result
    }
}
