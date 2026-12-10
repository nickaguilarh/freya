// swiftlint:disable line_length file_length
import Foundation

/// The automation tools of the AI and of the MCP server ("send a weekly summary every Friday at 5pm").
/// Everything goes through `AutomationSession`, so the scheduler and the open window stay in sync.
@MainActor
final class AutomationToolbox: AIToolProvider {
    static let prefix = "automation_"
    let id = "automations"
    let title = "Automations"

    let tools: [AIToolSpec]
    private let session: AutomationSession
    private let now: () -> Date

    init(session: AutomationSession, now: @escaping () -> Date = { Date() }) {
        self.session = session
        self.now = now
        self.tools = Self.specs()
    }

    func call(name: String, argumentsJSON: String) async -> AIToolResult {
        guard name.hasPrefix(Self.prefix), tools.contains(where: { $0.name == name }) else {
            return .failure("Unknown tool '\(name)'. Available tools: \(tools.map(\.name).joined(separator: ", ")).")
        }
        do {
            let args = try ToolArgs(json: argumentsJSON)
            switch String(name.dropFirst(Self.prefix.count)) {
            case "list": return .ok(try ToolArgs.encode(["automations": session.automations.map(json)]))
            case "create": return try await create(args)
            case "update": return try await update(args)
            case "delete": return try await delete(args)
            case "set_enabled": return try await setEnabled(args)
            case "run_now": return try await runNow(args)
            default: return .failure("Unknown tool '\(name)'.")
            }
        } catch let error as ToolArgError {
            return .failure(error.message)
        } catch {
            return .failure("Unexpected error: \(error.localizedDescription)")
        }
    }

    // MARK: - Use cases

    private func create(_ args: ToolArgs) async throws -> AIToolResult {
        let title = try args.string("title", trimmed: true, nonEmpty: true)
        var automation = session.draft(title: title)
        automation.title = title
        automation.schedule = try args.has("schedule") ? parseSchedule(args.object("schedule")) : .manual
        automation.action = try parseAction(args.object("action"))
        automation.deliveries = try args.has("deliveries") ? parseDeliveries(args) : [.notification]
        automation.toolPolicy = try parsePolicy(args) ?? .readOnly
        automation.parameters = try parseParameters(args) ?? []
        automation.allowedTools = try parseAllowedTools(args) ?? nil
        automation.projectID = try args.optionalUUID("project_id")
        automation.shortcutName = try parseShortcut(args, excluding: nil) ?? nil
        automation.isEnabled = try args.optionalBool("enabled") ?? true
        await session.add(automation)
        return .ok(try ToolArgs.encode(response(automation, extra: ["created": true])))
    }

    private func update(_ args: ToolArgs) async throws -> AIToolResult {
        var automation = try existing(args)
        if let title = try args.optionalString("title")?.trimmingCharacters(in: .whitespacesAndNewlines) {
            if title.isEmpty { throw ToolArgError("'title' must not be empty.") }
            automation.title = title
        }
        if args.has("schedule") { automation.schedule = try parseSchedule(args.object("schedule")) }
        if args.has("action") { automation.action = try parseAction(args.object("action")) }
        if args.has("deliveries") { automation.deliveries = try parseDeliveries(args) }
        if let policy = try parsePolicy(args) { automation.toolPolicy = policy }
        if let parameters = try parseParameters(args) { automation.parameters = parameters }
        if let allowed = try parseAllowedTools(args) { automation.allowedTools = allowed }
        if args.hasKey("project_id") { automation.projectID = try args.optionalUUID("project_id") }
        if args.hasKey("shortcut_name") { automation.shortcutName = try parseShortcut(args, excluding: automation.id) ?? nil }
        if let enabled = try args.optionalBool("enabled") { automation.isEnabled = enabled }
        await session.update(automation)
        return .ok(try ToolArgs.encode(response(automation, extra: ["updated": true])))
    }

    private func delete(_ args: ToolArgs) async throws -> AIToolResult {
        let automation = try existing(args)
        await session.delete(id: automation.id)
        return .ok(try ToolArgs.encode(["deleted": automation.id.uuidString, "title": automation.title]))
    }

    private func setEnabled(_ args: ToolArgs) async throws -> AIToolResult {
        let automation = try existing(args)
        guard let enabled = try args.optionalBool("enabled") else { throw ToolArgError("Missing required argument 'enabled'.") }
        await session.setEnabled(id: automation.id, enabled)
        var updated = automation
        updated.isEnabled = enabled
        return .ok(try ToolArgs.encode(response(session.automations.first { $0.id == automation.id } ?? updated)))
    }

    private func runNow(_ args: ToolArgs) async throws -> AIToolResult {
        let automation = try existing(args)
        let overrides = try parseParameters(args)?.reduce(into: [String: String]()) { $0[$1.name] = $1.value } ?? [:]
        return await session.runNow(id: automation.id, parameters: overrides)
    }

    private func existing(_ args: ToolArgs) throws -> Automation {
        let id = try args.uuid("automation_id")
        guard let automation = session.automations.first(where: { $0.id == id }) else {
            throw ToolArgError("No automation with id \(id.uuidString). Use automation_list to see the ids.")
        }
        return automation
    }

    // MARK: - Parsing

    private func parseSchedule(_ object: ToolArgs) throws -> AutomationSchedule {
        switch try object.string("type").lowercased() {
        case "manual":
            return .manual
        case "once":
            let text = try object.string("date", trimmed: true, nonEmpty: true)
            guard var date = ToolArgs.parseDate(text) else {
                throw ToolArgError("schedule.date must be ISO-8601, e.g. 2026-12-31T17:00:00-06:00 or 2026-12-31 (then hour/minute apply, default 09:00).")
            }
            if !text.contains("T") {
                let hour = try hourValue(object), minute = try minuteValue(object)
                date = Calendar.current.date(bySettingHour: hour ?? 9, minute: minute ?? 0, second: 0, of: date) ?? date
            }
            guard date > now() else { throw ToolArgError("schedule.date is in the past. Current time: \(ToolArgs.iso(now())).") }
            return .once(date)
        case "daily":
            guard let hour = try hourValue(object) else { throw ToolArgError("schedule.hour (0-23) is required for a daily schedule.") }
            return .daily(hour: hour, minute: try minuteValue(object) ?? 0, weekdays: try weekdays(object))
        default:
            throw ToolArgError("schedule.type must be 'manual', 'once' or 'daily'.")
        }
    }

    private func hourValue(_ object: ToolArgs) throws -> Int? {
        guard let hour = try object.optionalInt("hour") else { return nil }
        guard (0...23).contains(hour) else { throw ToolArgError("schedule.hour must be between 0 and 23.") }
        return hour
    }

    private func minuteValue(_ object: ToolArgs) throws -> Int? {
        guard let minute = try object.optionalInt("minute") else { return nil }
        guard (0...59).contains(minute) else { throw ToolArgError("schedule.minute must be between 0 and 59.") }
        return minute
    }

    /// Names (`friday`, `fri`) or 1-7 (1 = Sunday ... 7 = Saturday). Empty means every day.
    private func weekdays(_ object: ToolArgs) throws -> Set<Int> {
        guard object.has("weekdays") else { return [] }
        guard let items = object.raw("weekdays") as? [Any] else {
            throw ToolArgError("schedule.weekdays must be an array such as [\"fri\"] or [6] (1 = Sunday ... 7 = Saturday).")
        }
        let names = ["sun": 1, "mon": 2, "tue": 3, "wed": 4, "thu": 5, "fri": 6, "sat": 7]
        var result = Set<Int>()
        for item in items {
            if let number = item as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), (1...7).contains(number.intValue) {
                result.insert(number.intValue)
            } else if let text = (item as? String)?.lowercased(), let day = names[String(text.prefix(3))] {
                result.insert(day)
            } else {
                throw ToolArgError("Invalid weekday \(item). Use names (monday...sunday) or numbers 1-7 (1 = Sunday).")
            }
        }
        return result
    }

    private func parseAction(_ object: ToolArgs) throws -> AutomationAction {
        switch try object.string("type").lowercased() {
        case "reminder":
            return .reminder(text: try object.string("text", trimmed: true, nonEmpty: true))
        case "prompt":
            return .prompt(text: try object.string("text", trimmed: true, nonEmpty: true))
        case "tool":
            let name = try object.string("name", trimmed: true, nonEmpty: true)
            if name.hasPrefix(Self.prefix + "run_now") || name.hasPrefix(ShortcutProvider.prefix) {
                throw ToolArgError("An automation cannot run another automation or shortcut as its tool.")
            }
            var json = "{}"
            if object.has("arguments") {
                guard let arguments = object.raw("arguments") as? [String: Any] else { throw ToolArgError("action.arguments must be a JSON object.") }
                json = try ToolArgs.encode(arguments)
            }
            return .tool(name: name, argumentsJSON: json)
        default:
            throw ToolArgError("action.type must be 'reminder' (text), 'prompt' (text) or 'tool' (name, arguments).")
        }
    }

    private func parseDeliveries(_ args: ToolArgs) throws -> [AutomationDelivery] {
        guard let items = args.raw("deliveries") as? [Any] else {
            throw ToolArgError("'deliveries' must be an array, e.g. [{\"type\":\"slack\"}, {\"type\":\"notification\"}].")
        }
        var result: [AutomationDelivery] = []
        for item in items {
            let object: ToolArgs
            if let text = item as? String { object = ToolArgs(values: ["type": text]) } else if let dict = item as? [String: Any] { object = ToolArgs(values: dict) } else {
                throw ToolArgError("Each delivery must be an object with a 'type'.")
            }
            let delivery: AutomationDelivery
            switch try object.string("type").lowercased() {
            case "notification": delivery = .notification
            case "chat": delivery = .chat
            case "slack":
                let channel = try object.optionalString("channel")?.trimmingCharacters(in: .whitespacesAndNewlines)
                delivery = .slack(channel: (channel?.isEmpty ?? true) ? nil : channel)
            case "card": delivery = .card(columnID: try object.uuid("column_id"))
            default: throw ToolArgError("delivery.type must be 'notification', 'slack' (optional channel), 'card' (column_id) or 'chat'.")
            }
            if !result.contains(delivery) { result.append(delivery) }
        }
        return result
    }

    private func parsePolicy(_ args: ToolArgs) throws -> ToolPolicy? {
        guard let text = try args.optionalString("tool_policy") else { return nil }
        let value = text.trimmingCharacters(in: .whitespaces).lowercased()
        if value == "readonly" || value == "read_only" { return .readOnly }
        if value == "all" { return .all }
        throw ToolArgError("'tool_policy' must be 'readOnly' (default) or 'all'.")
    }

    /// `allowed_tools: [names]` picks the tools one by one; `null` or absent leaves the policy in charge.
    /// Returns `.some(nil)` to clear, `.some(list)` to set, nil when absent.
    private func parseAllowedTools(_ args: ToolArgs) throws -> [String]?? {
        guard args.hasKey("allowed_tools") else { return nil }
        guard args.has("allowed_tools") else { return .some(nil) }
        guard let items = args.raw("allowed_tools") as? [String] else { throw ToolArgError("'allowed_tools' must be an array of tool names.") }
        let known = Set(session.availableTools.map(\.name))
        if let unknown = items.first(where: { !known.contains($0) }) {
            throw ToolArgError("Unknown tool '\(unknown)'. Use the names the assistant has.")
        }
        return .some(items)
    }

    /// `{"channel": "#rdd-daily"}` or `{"channel": {"value": "#rdd-daily", "note": "where to post"}}`. nil = absent.
    private func parseParameters(_ args: ToolArgs) throws -> [AutomationParameter]? {
        guard args.has("parameters") else { return nil }
        guard let object = args.raw("parameters") as? [String: Any] else {
            throw ToolArgError("'parameters' must be an object such as {\"channel\": \"#rdd-daily\"}.")
        }
        var result: [AutomationParameter] = []
        for (name, raw) in object.sorted(by: { $0.key < $1.key }) {
            guard AutomationParameter.isValid(name: name) else {
                throw ToolArgError("Parameter name '\(name)' must be lowercase letters, digits and _, starting with a letter.")
            }
            if let text = raw as? String {
                result.append(AutomationParameter(name: name, value: text))
            } else if let detail = raw as? [String: Any] {
                result.append(AutomationParameter(name: name, value: (detail["value"] as? String) ?? "", note: (detail["note"] as? String) ?? ""))
            } else {
                throw ToolArgError("Parameter '\(name)' must be a string or {value, note}.")
            }
        }
        return result
    }

    /// Returns `.some(nil)` to clear the shortcut, `.some(name)` to set it, `nil` when absent.
    private func parseShortcut(_ args: ToolArgs, excluding id: UUID?) throws -> String?? {
        guard args.hasKey("shortcut_name") else { return nil }
        guard let raw = try args.optionalString("shortcut_name")?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return .some(nil) }
        let name = raw.lowercased()
        let valid = name.range(of: "^[a-z][a-z0-9_]{0,40}$", options: .regularExpression) != nil
        guard valid else { throw ToolArgError("'shortcut_name' must be snake_case: lowercase letters, digits and _, starting with a letter (max 41 characters).") }
        if session.automations.contains(where: { $0.id != id && $0.shortcutName == name }) {
            throw ToolArgError("The shortcut name '\(name)' is already used by another automation.")
        }
        return .some(name)
    }

    // MARK: - Output

    private func response(_ automation: Automation, extra: [String: Any] = [:]) -> [String: Any] {
        var result = json(automation)
        for (key, value) in extra { result[key] = value }
        if automation.toolPolicy == .all {
            result["warning"] = "tool_policy is 'all': when this automation runs unattended it may use tools that create, edit or delete data. Use 'readOnly' unless that is intended."
        }
        return result
    }

    private func json(_ automation: Automation) -> [String: Any] {
        var result: [String: Any] = [
            "id": automation.id.uuidString,
            "title": automation.title,
            "enabled": automation.isEnabled,
            "schedule": Self.scheduleJSON(automation.schedule),
            "action": Self.actionJSON(automation.action),
            "deliveries": automation.deliveries.map(Self.deliveryJSON),
            "tool_policy": automation.toolPolicy.rawValue,
            "allowed_tools": automation.allowedTools.map { $0 as Any } ?? NSNull(),
            "next_fire": session.nextFire(of: automation).map(ToolArgs.iso) ?? NSNull(),
            "project_id": automation.projectID.map { $0.uuidString as Any } ?? NSNull(),
            "shortcut_name": automation.shortcutName.map { $0 as Any } ?? NSNull(),
            "last_run_at": automation.lastRunAt.map(ToolArgs.iso) ?? NSNull(),
            "parameters": Dictionary(uniqueKeysWithValues: automation.parameters.map { ($0.name, $0.value) })
        ]
        if let text = automation.lastResult { result["last_result"] = String(text.prefix(500)) }
        if let text = automation.lastError { result["last_error"] = String(text.prefix(500)) }
        if let tool = automation.shortcutName { result["shortcut_tool"] = ShortcutProvider.prefix + tool }
        return result
    }

    static func scheduleJSON(_ schedule: AutomationSchedule) -> [String: Any] {
        switch schedule {
        case .manual: return ["type": "manual"]
        case .once(let date): return ["type": "once", "date": ToolArgs.iso(date)]
        case .daily(let hour, let minute, let weekdays):
            return ["type": "daily", "hour": hour, "minute": minute, "weekdays": weekdays.sorted()]
        }
    }

    static func actionJSON(_ action: AutomationAction) -> [String: Any] {
        switch action {
        case .reminder(let text): return ["type": "reminder", "text": text]
        case .prompt(let text): return ["type": "prompt", "text": text]
        case .tool(let name, let arguments): return ["type": "tool", "name": name, "arguments_json": arguments]
        }
    }

    static func deliveryJSON(_ delivery: AutomationDelivery) -> [String: Any] {
        switch delivery {
        case .notification: return ["type": "notification"]
        case .chat: return ["type": "chat"]
        case .slack(let channel): return channel.map { ["type": "slack", "channel": $0] } ?? ["type": "slack"]
        case .card(let columnID): return ["type": "card", "column_id": columnID.uuidString]
        }
    }
}

// MARK: - Specs

private extension AutomationToolbox {
    static func specs() -> [AIToolSpec] {
        let id = ["automation_id": ToolArgs.prop("string", "Automation id (UUID string). See automation_list.")]
        let fields: [String: [String: Any]] = [
            "schedule": [
                "type": "object",
                "description": "When it fires. {type:'manual'} (only on demand), {type:'once', date:'2026-12-31T17:00:00-06:00'} or {type:'daily', hour:17, minute:0, weekdays:['fri']}. Omit weekdays for every day. Weekdays are names or 1-7 (1 = Sunday).",
                "properties": [
                    "type": ["type": "string", "enum": ["manual", "once", "daily"]],
                    "date": ["type": "string"], "hour": ["type": "integer"], "minute": ["type": "integer"],
                    "weekdays": ["type": "array", "items": ["type": ["string", "integer"]]]
                ] as [String: Any],
                "required": ["type"]
            ],
            "action": [
                "type": "object",
                "description": "What it does. {type:'reminder', text} only delivers the text; {type:'prompt', text} asks the assistant (with tools) and delivers the answer; {type:'tool', name, arguments} runs one tool directly.",
                "properties": [
                    "type": ["type": "string", "enum": ["reminder", "prompt", "tool"]],
                    "text": ["type": "string"], "name": ["type": "string"], "arguments": ["type": "object"]
                ] as [String: Any],
                "required": ["type"]
            ],
            "deliveries": [
                "type": "array",
                "description": "Where the result goes. Default [{type:'notification'}]. Types: notification, slack (optional channel), card (column_id), chat.",
                "items": ["type": "object", "properties": [
                    "type": ["type": "string", "enum": ["notification", "slack", "card", "chat"]],
                    "channel": ["type": "string"], "column_id": ["type": "string"]
                ] as [String: Any], "required": ["type"]] as [String: Any]
            ],
            "tool_policy": ["type": "string", "enum": ["readOnly", "all"],
                            "description": "Tools a prompt action may use while unattended. Default readOnly. 'all' lets it change data. To allow only some tools (e.g. read tools plus slack send_message) use allowed_tools."],
            "allowed_tools": ["type": "array", "items": ["type": "string"],
                              "description": "Exact tool names a prompt action may use, replacing tool_policy. Null goes back to the policy."],
            "parameters": ["type": "object",
                           "description": "Named values the prompt can use as {{name}}, e.g. {\"channel\": \"#rdd-daily\"}. Callers can override them per run."],
            "project_id": ToolArgs.prop("string", "Project id (UUID) giving context: repos, Slack channel, board. Null clears it."),
            "shortcut_name": ToolArgs.prop("string", "snake_case name; exposes the automation as the tool shortcut_<name>. Null clears it."),
            "enabled": ToolArgs.prop("boolean", "Whether the schedule is active. Default true.")
        ]
        let title = ToolArgs.prop("string", "Short title.")
        return [
            spec("list", "List all automations with their schedule, action, deliveries, next_fire (ISO-8601) and last result.", [:], [], readOnly: true),
            spec("create", "Create an automation, e.g. 'send a weekly summary every Friday at 5pm' or 'draft my daily at 8am'. Returns it with next_fire.",
                 fields.merging(["title": title]) { $1 }, ["title", "action"]),
            spec("update", "Edit an automation. Only the given fields change; schedule, action and deliveries are replaced whole.",
                 id.merging(fields) { $1 }.merging(["title": title]) { $1 }, ["automation_id"]),
            spec("delete", "Permanently delete an automation.", id, ["automation_id"]),
            spec("set_enabled", "Turn an automation's schedule on or off.",
                 id.merging(["enabled": ToolArgs.prop("boolean", "true to enable, false to disable.")]) { $1 }, ["automation_id", "enabled"]),
            spec("run_now", "Run an automation immediately and deliver its result. 'parameters' overrides its parameters for this run only.",
                 id.merging(["parameters": ["type": "object", "description": "Per-run values for the automation's {{name}} parameters."]]) { $1 }, ["automation_id"])
        ]
    }

    static func spec(_ name: String, _ description: String, _ properties: [String: [String: Any]],
                     _ required: [String], readOnly: Bool = false) -> AIToolSpec {
        ToolArgs.spec(prefix + name, description, properties, required, readOnly: readOnly)
    }
}

// MARK: - Shared argument helpers (also used by the shortcut, project and git providers)

struct ToolArgError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

struct ToolArgs {
    private let values: [String: Any]

    init(values: [String: Any]) { self.values = values }

    init(json: String) throws {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { values = [:]; return }
        guard let data = trimmed.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ToolArgError("The arguments are not valid JSON. Send a single JSON object, for example {\"title\": \"...\"}.")
        }
        values = object
    }

    /// Present and not null.
    func has(_ key: String) -> Bool { raw(key) != nil }
    /// Present, even when null (to tell "clear it" from "not given").
    func hasKey(_ key: String) -> Bool { values[key] != nil }

    func raw(_ key: String) -> Any? {
        guard let value = values[key], !(value is NSNull) else { return nil }
        return value
    }

    func object(_ key: String) throws -> ToolArgs {
        guard let value = raw(key) else { throw ToolArgError("Missing required argument '\(key)'.") }
        guard let dict = value as? [String: Any] else { throw ToolArgError("'\(key)' must be an object.") }
        return ToolArgs(values: dict)
    }

    func string(_ key: String, trimmed: Bool = false, nonEmpty: Bool = false) throws -> String {
        guard let value = raw(key) else { throw ToolArgError("Missing required argument '\(key)'.") }
        guard let text = value as? String else { throw ToolArgError("'\(key)' must be a string.") }
        let result = trimmed ? text.trimmingCharacters(in: .whitespacesAndNewlines) : text
        if nonEmpty && result.isEmpty { throw ToolArgError("'\(key)' must not be empty.") }
        return result
    }

    func optionalString(_ key: String) throws -> String? {
        guard let value = raw(key) else { return nil }
        guard let text = value as? String else { throw ToolArgError("'\(key)' must be a string.") }
        return text
    }

    func uuid(_ key: String) throws -> UUID {
        guard raw(key) != nil else { throw ToolArgError("Missing required argument '\(key)'.") }
        return try optionalUUID(key) ?? UUID()
    }

    func optionalUUID(_ key: String) throws -> UUID? {
        guard let value = raw(key) else { return nil }
        guard let text = value as? String, let id = UUID(uuidString: text.trimmingCharacters(in: .whitespaces)) else {
            throw ToolArgError("'\(key)' must be a UUID string such as 3F2504E0-4F89-41D3-9A0C-0305E82C3301.")
        }
        return id
    }

    func optionalInt(_ key: String) throws -> Int? {
        guard let value = raw(key) else { return nil }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue == number.doubleValue.rounded(), abs(number.doubleValue) < 1e9 else {
            throw ToolArgError("'\(key)' must be an integer.")
        }
        return number.intValue
    }

    func optionalBool(_ key: String) throws -> Bool? {
        guard let value = raw(key) else { return nil }
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
            throw ToolArgError("'\(key)' must be true or false.")
        }
        return number.boolValue
    }

    func optionalStrings(_ key: String) throws -> [String]? {
        guard let value = raw(key) else { return nil }
        guard let items = value as? [Any], items.allSatisfy({ $0 is String }) else { throw ToolArgError("'\(key)' must be an array of strings.") }
        return items.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    // MARK: Static helpers

    static func encode(_ object: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = .current
        return formatter.string(from: date)
    }

    /// Full ISO-8601, `YYYY-MM-DDTHH:mm[:ss]` (local time) or `YYYY-MM-DD` (local midnight).
    static func parseDate(_ text: String) -> Date? {
        let full = ISO8601DateFormatter()
        full.formatOptions = [.withInternetDateTime]
        if let date = full.date(from: text) { return date }
        full.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = full.date(from: text) { return date }
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = .current
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    static func prop(_ type: String, _ description: String) -> [String: Any] {
        ["type": type, "description": description]
    }

    static func spec(_ name: String, _ description: String, _ properties: [String: [String: Any]],
                     _ required: [String], readOnly: Bool = false) -> AIToolSpec {
        let schema: [String: Any] = ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
        let data = (try? JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys])) ?? Data("{}".utf8)
        return AIToolSpec(name: name, description: description, inputSchemaJSON: String(decoding: data, as: UTF8.self), readOnly: readOnly)
    }
}
// swiftlint:enable line_length
