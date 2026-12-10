import Foundation

/// When an automation fires. No cron strings and no repeating timers: the scheduler asks for the next
/// fire date and sets one one-shot timer. "Every Friday at 5pm" is `daily` on weekday 6.
enum AutomationSchedule: Codable, Equatable, Sendable {
    /// Only runs when the user (or an AI tool) asks. This is a "shortcut".
    case manual
    case once(Date)
    /// `weekdays` use `Calendar` numbering (1 = Sunday ... 7 = Saturday); empty means every day.
    case daily(hour: Int, minute: Int, weekdays: Set<Int>)

    /// The first fire date strictly after `date`, or `nil` when it never fires again.
    func nextFire(after date: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .manual:
            return nil
        case .once(let when):
            return when > date ? when : nil
        case .daily(let hour, let minute, let weekdays):
            let start = calendar.startOfDay(for: date)
            for offset in 0...8 {
                guard let day = calendar.date(byAdding: .day, value: offset, to: start),
                      let candidate = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day),
                      candidate > date else { continue }
                if weekdays.isEmpty || weekdays.contains(calendar.component(.weekday, from: candidate)) { return candidate }
            }
            return nil
        }
    }
}

/// What an automation does when it fires.
enum AutomationAction: Codable, Equatable, Sendable {
    /// Just delivers `text`.
    case reminder(text: String)
    /// Runs `text` through the assistant with tools (see `ToolPolicy`) and delivers its answer.
    case prompt(text: String)
    /// Runs one registered tool directly and delivers its output (a "shortcut" with no AI).
    case tool(name: String, argumentsJSON: String)
}

/// Where the result goes. An automation can have several.
enum AutomationDelivery: Codable, Equatable, Sendable {
    case notification
    /// `nil` channel uses the one configured for Slack in the preferences (or the project's).
    case slack(channel: String?)
    /// Adds a card with the result to this column.
    case card(columnID: UUID)
    /// Appends the result to the chat history.
    case chat
}

/// Which tools an unattended AI run may call. Read-only by default; writing is an explicit opt-in.
enum ToolPolicy: String, Codable, Sendable {
    case readOnly
    case all
}

/// A named value an automation's instructions can use as `{{name}}`, and that a caller (the user, or an AI
/// through the shortcut tool) can override for one run: where to send, which project, a date.
struct AutomationParameter: Codable, Equatable, Sendable {
    var name: String
    var value: String
    var note: String

    init(name: String, value: String = "", note: String = "") {
        self.name = name
        self.value = value
        self.note = note
    }

    /// Names are lowercase letters, digits and `_`, starting with a letter.
    static func isValid(name: String) -> Bool {
        name.range(of: "^[a-z][a-z0-9_]{0,30}$", options: .regularExpression) != nil
    }

    /// The prompt with `{{name}}` replaced, followed by the list of parameters so the model sees them even when
    /// the text does not mention them. `overrides` win over the saved values.
    static func resolve(prompt: String, parameters: [AutomationParameter], overrides: [String: String]) -> String {
        guard !parameters.isEmpty else { return prompt }
        var text = prompt
        var lines: [String] = []
        for parameter in parameters {
            let value = overrides[parameter.name] ?? parameter.value
            text = text.replacingOccurrences(of: "{{\(parameter.name)}}", with: value)
            lines.append("- \(parameter.name): \(value.isEmpty ? "(not set)" : value)\(parameter.note.isEmpty ? "" : " (\(parameter.note))")")
        }
        text += "\n\nParameters for this run:\n" + lines.joined(separator: "\n")
        return text
    }
}

struct Automation: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var title: String
    var schedule: AutomationSchedule
    var action: AutomationAction
    var deliveries: [AutomationDelivery]
    var toolPolicy: ToolPolicy
    /// Context for the AI run (repo paths, Slack channel, linked board). Optional.
    var projectID: UUID?
    var isEnabled: Bool
    /// When set, the automation is also exposed as the tool `shortcut_<shortcutName>` (snake_case).
    var shortcutName: String?
    var lastRunAt: Date?
    var lastResult: String?
    var lastError: String?
    /// Values the instructions use as `{{name}}`; callers can override them per run.
    var parameters: [AutomationParameter] = []
    /// nil = the tools follow `toolPolicy`. Otherwise exactly these tool names (the user's own choice, write tools
    /// included) and nothing else.
    var allowedTools: [String]?
    var createdAt: Date
    var updatedAt: Date
}

/// Port: persistence of automations. `save` is an upsert by `id`.
protocol AutomationStore: AnyObject, Sendable {
    /// Ordered by `createdAt`.
    func automations() async throws -> [Automation]
    func save(_ automation: Automation) async throws
    func deleteAutomation(id: UUID) async throws
}

/// In-memory fake for tests and `--debug-*` runs.
final class InMemoryAutomationStore: AutomationStore, @unchecked Sendable {
    private let lock = NSLock()
    private var byID: [UUID: Automation] = [:]

    init() {}

    func automations() async throws -> [Automation] {
        lock.lock()
        defer { lock.unlock() }
        return byID.values.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
    }

    func save(_ automation: Automation) async throws {
        lock.lock()
        defer { lock.unlock() }
        byID[automation.id] = automation
    }

    func deleteAutomation(id: UUID) async throws {
        lock.lock()
        defer { lock.unlock() }
        byID[id] = nil
    }
}

/// Port: runs an AI prompt with tools, for automations. The adapter filters the tools by `policy`.
@MainActor
protocol AutomationRunning: AnyObject {
    func run(prompt: String, policy: ToolPolicy, projectID: UUID?) async throws -> String
    /// Same, and fills `recorder` with what the run did (prompts, tools offered and hidden, every call).
    /// `allowedTools` non-nil replaces the policy with an explicit list of tool names.
    func run(prompt: String, policy: ToolPolicy, projectID: UUID?, allowedTools: [String]?,
             recorder: AutomationRunRecorder) async throws -> String
}

extension AutomationRunning {
    func run(prompt: String, policy: ToolPolicy, projectID: UUID?, allowedTools: [String]?,
             recorder: AutomationRunRecorder) async throws -> String {
        recorder.trace.prompt = prompt
        return try await run(prompt: prompt, policy: policy, projectID: projectID)
    }
}

/// Fake: returns canned text and records the calls.
@MainActor
final class InMemoryAutomationRunner: AutomationRunning {
    var reply = "ok"
    var error: Error?
    private(set) var calls: [(prompt: String, policy: ToolPolicy, projectID: UUID?)] = []

    init() {}

    func run(prompt: String, policy: ToolPolicy, projectID: UUID?) async throws -> String {
        calls.append((prompt, policy, projectID))
        if let error { throw error }
        return reply
    }
}
