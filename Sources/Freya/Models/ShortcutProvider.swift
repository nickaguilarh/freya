import Foundation

/// Dynamic provider: every automation with a `shortcutName` is one tool `shortcut_<name>`, so actions
/// the user (or the AI) defined work like any other tool, also over MCP. The list is rebuilt on every
/// access, so adding or removing a shortcut shows up at once.
@MainActor
final class ShortcutProvider: AIToolProvider {
    static let prefix = "shortcut_"
    let id = "shortcuts"
    let title = "Shortcuts"

    private let session: AutomationSession

    init(session: AutomationSession) {
        self.session = session
    }

    var tools: [AIToolSpec] {
        session.automations.compactMap { automation in
            guard let name = automation.shortcutName, !name.isEmpty else { return nil }
            var properties: [String: Any] = ["input": ["type": "string", "description": "Optional extra text appended to the prompt."]]
            for parameter in automation.parameters where properties[parameter.name] == nil {
                let note = parameter.note.isEmpty ? "" : " \(parameter.note)."
                let fallback = parameter.value.isEmpty ? "(none)" : parameter.value
                properties[parameter.name] = ["type": "string", "description": "Parameter \(parameter.name).\(note) Default: \(fallback)."]
            }
            let schema: [String: Any] = ["type": "object", "properties": properties, "additionalProperties": false]
            let data = (try? JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys])) ?? Data("{}".utf8)
            return AIToolSpec(name: Self.prefix + name,
                              description: "Runs the shortcut \"\(automation.title)\" and delivers its result.",
                              inputSchemaJSON: String(decoding: data, as: UTF8.self), readOnly: false)
        }
    }

    func call(name: String, argumentsJSON: String) async -> AIToolResult {
        guard name.hasPrefix(Self.prefix),
              let automation = session.automations.first(where: { $0.shortcutName == String(name.dropFirst(Self.prefix.count)) }) else {
            return .failure("Unknown tool '\(name)'. Available tools: \(tools.map(\.name).joined(separator: ", ")).")
        }
        do {
            let args = try ToolArgs(json: argumentsJSON)
            let input = try args.optionalString("input")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            var overrides: [String: String] = [:]
            for parameter in automation.parameters {
                if let value = try args.optionalString(parameter.name) { overrides[parameter.name] = value }
            }
            guard !input.isEmpty, case .prompt(let text) = automation.action else {
                return await session.runNow(id: automation.id, parameters: overrides)
            }
            // The input only applies to this run: run a copy with the extra text, without saving it.
            var copy = automation
            copy.action = .prompt(text: text + "\n\n" + input)
            return await run(copy, parameters: overrides)
        } catch let error as ToolArgError {
            return .failure(error.message)
        } catch {
            return .failure("Unexpected error: \(error.localizedDescription)")
        }
    }

    private func run(_ automation: Automation, parameters: [String: String]) async -> AIToolResult {
        // `runNow` takes an id, so the extra text goes in through a temporary update of the action.
        guard let original = session.automations.first(where: { $0.id == automation.id }) else { return .failure("The shortcut no longer exists.") }
        await session.update(automation)
        let result = await session.runNow(id: automation.id, parameters: parameters)
        var restored = session.automations.first { $0.id == automation.id } ?? original
        restored.action = original.action
        await session.update(restored)
        return result
    }
}
