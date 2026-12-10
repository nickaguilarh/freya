import Foundation

enum SlackMCPError: LocalizedError, Equatable {
    case notConnected
    case channelNotFound(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .notConnected:
            return "Connect the Slack MCP server in Integrations → MCP servers and sign in."
        case .channelNotFound(let name): return "Could not find the Slack channel \(name)."
        case .failed(let detail): return "Slack: \(detail)"
        }
    }
}

/// `SlackPort` over the tools of a connected Slack MCP server, so one sign-in covers reading and sending.
/// The tool names get the server's prefix (`slack__slack_send_message`), so tools are found by suffix, and the
/// argument names are read from each tool's schema.
@MainActor
final class SlackMCPClient: SlackPort {
    private let tools: any AIToolRunning

    init(tools: any AIToolRunning) { self.tools = tools }

    var isAvailable: Bool { sendTool != nil }

    func checkConnection() async throws -> SlackWorkspace {
        guard sendTool != nil else { throw SlackMCPError.notConnected }
        return SlackWorkspace(team: "Slack MCP", user: "signed in")
    }

    func postMessage(_ text: String, channel: String) async throws {
        guard let send = sendTool else { throw SlackMCPError.notConnected }
        let id = try await channelID(for: channel)
        let arguments: [String: Any] = [Self.argument(in: send, among: ["channel_id", "channel"]): id,
                                        Self.argument(in: send, among: ["message", "text"]): text]
        let result = await call(send, arguments)
        if result.isError { throw SlackMCPError.failed(String(result.text.prefix(200))) }
    }

    // MARK: Private

    private var sendTool: AIToolSpec? {
        tools.tools.first { $0.name.hasSuffix("send_message") && !$0.name.contains("draft") && !$0.name.contains("schedule") }
    }

    private var searchTool: AIToolSpec? { tools.tools.first { $0.name.hasSuffix("search_channels") } }

    private func call(_ tool: AIToolSpec, _ arguments: [String: Any]) async -> AIToolResult {
        guard let data = try? JSONSerialization.data(withJSONObject: arguments) else { return .failure("bad arguments") }
        return await tools.call(name: tool.name, argumentsJSON: String(decoding: data, as: UTF8.self))
    }

    /// The first of `names` the tool's schema declares, else the first name.
    private static func argument(in tool: AIToolSpec, among names: [String]) -> String {
        let object = try? JSONSerialization.jsonObject(with: Data(tool.inputSchemaJSON.utf8)) as? [String: Any]
        let properties = (object?["properties"] as? [String: Any]) ?? [:]
        return names.first { properties[$0] != nil } ?? names[0]
    }

    /// Slack wants a channel id; a name like `#general` is looked up with the search tool.
    func channelID(for channel: String) async throws -> String {
        let trimmed = channel.trimmingCharacters(in: .whitespaces)
        if Self.isChannelID(trimmed) { return trimmed }
        let name = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard let search = searchTool else { throw SlackMCPError.channelNotFound(trimmed) }
        let result = await call(search, [Self.argument(in: search, among: ["query", "name"]): name])
        if result.isError { throw SlackMCPError.failed(String(result.text.prefix(200))) }
        // Prefer the line that names the channel and carries an id; else the only id in the answer.
        let lines = result.text.split(separator: "\n").map(String.init)
        for line in lines {
            if let id = Self.idNearest(to: name, in: line) { return id }
        }
        if let id = Self.firstID(in: result.text), Set(Self.allIDs(in: result.text)).count == 1 { return id }
        throw SlackMCPError.channelNotFound(trimmed)
    }

    static func isChannelID(_ text: String) -> Bool {
        text.range(of: "^[CGD][A-Z0-9]{8,}$", options: .regularExpression) != nil
    }

    private static func allIDs(in text: String) -> [String] {
        let pattern = "\\b[CGD][A-Z0-9]{8,}\\b"
        var found: [String] = []
        var range = text.startIndex..<text.endIndex
        while let match = text.range(of: pattern, options: .regularExpression, range: range) {
            found.append(String(text[match]))
            range = match.upperBound..<text.endIndex
        }
        return found
    }

    private static func firstID(in text: String) -> String? { allIDs(in: text).first }

    /// The id closest to the channel name in a line that holds several channels.
    private static func idNearest(to name: String, in line: String) -> String? {
        guard let nameRange = line.range(of: name, options: .caseInsensitive) else { return nil }
        let origin = line.distance(from: line.startIndex, to: nameRange.lowerBound)
        var best: (id: String, distance: Int)?
        var range = line.startIndex..<line.endIndex
        while let match = line.range(of: "\\b[CGD][A-Z0-9]{8,}\\b", options: .regularExpression, range: range) {
            let distance = abs(line.distance(from: line.startIndex, to: match.lowerBound) - origin)
            if best == nil || distance < best!.distance { best = (String(line[match]), distance) }
            range = match.upperBound..<line.endIndex
        }
        return best?.id
    }
}
