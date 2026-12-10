import Foundation

/// Exposes the tools of one external MCP server as an `AIToolProvider`. Names are namespaced
/// `<toolPrefix>__<tool>` so two servers never clash. The tool list is cached after `connect()`.
@MainActor
final class ExternalMCPProvider: AIToolProvider {
    let id: String
    let title: String

    private let config: MCPServerConfig
    private let makeTransport: () -> any MCPClientTransport
    private var transport: (any MCPClientTransport)?
    private var nextID = 0
    private var specs: [AIToolSpec] = []
    /// Namespaced name -> the server's own name.
    private var originalNames: [String: String] = [:]

    init(config: MCPServerConfig, makeTransport: @escaping () -> any MCPClientTransport) {
        self.config = config
        self.id = "mcp.\(config.id.uuidString.lowercased())"
        self.title = config.name
        self.makeTransport = makeTransport
    }

    var tools: [AIToolSpec] { specs }

    /// Handshake plus the first tool listing. Throws on failure and leaves nothing open.
    func connect() async throws {
        close()
        let fresh = makeTransport()
        transport = fresh
        do {
            let reply = try await request(on: fresh) { MCPClientWire.initializeRequest(id: $0) }
            _ = try MCPClientWire.parseInitialize(reply)
            _ = try await fresh.send(MCPClientWire.initializedNotification())
            try await loadTools(on: fresh)
        } catch {
            close()
            throw error
        }
    }

    /// Lists the tools again (the server may have changed them).
    func refresh() async throws {
        guard let transport else { throw MCPTransportError.closed("not connected") }
        try await loadTools(on: transport)
    }

    func close() {
        transport?.close()
        transport = nil
    }

    func call(name: String, argumentsJSON: String) async -> AIToolResult {
        guard let original = originalNames[name] else { return .failure("Unknown tool '\(name)'.") }
        do {
            return try await forward(original: original, argumentsJSON: argumentsJSON)
        } catch let error as MCPTransportError where error.isConnectionLost {
            // The connection died (child exited, session expired): reconnect once and retry.
            do {
                try await connect()
                guard let again = originalNames[name] else { return .failure("Tool '\(name)' is no longer offered.") }
                return try await forward(original: again, argumentsJSON: argumentsJSON)
            } catch {
                return .failure(Self.describe(error))
            }
        } catch {
            return .failure(Self.describe(error))
        }
    }

    // MARK: Private

    private func forward(original: String, argumentsJSON: String) async throws -> AIToolResult {
        guard let transport else { throw MCPTransportError.closed("not connected") }
        let reply = try await request(on: transport) {
            try MCPClientWire.toolsCallRequest(id: $0, name: original, argumentsJSON: argumentsJSON)
        }
        return try MCPClientWire.parseToolCall(reply)
    }

    private func request(on transport: any MCPClientTransport, build: (Int) throws -> Data) async throws -> Data {
        nextID += 1
        guard let reply = try await transport.send(try build(nextID)) else {
            throw MCPTransportError.badResponse("empty reply")
        }
        return reply
    }

    private func loadTools(on transport: any MCPClientTransport) async throws {
        var all: [AIToolSpec] = []
        var cursor: String?
        for _ in 0..<50 {
            let reply = try await request(on: transport) { MCPClientWire.toolsListRequest(id: $0, cursor: cursor) }
            let page = try MCPClientWire.parseToolsList(reply)
            all += page.tools
            cursor = page.nextCursor
            if cursor == nil || all.count >= 1000 { break }
        }
        var used = Set<String>()
        var names: [String: String] = [:]
        specs = all.compactMap { tool in
            guard !names.values.contains(tool.name) else { return nil }
            let exposed = Self.uniqueName(prefix: config.toolPrefix, tool: tool.name, used: &used)
            names[exposed] = tool.name
            var spec = tool
            spec.name = exposed
            return spec
        }
        originalNames = names
    }

    private static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    /// `<prefix>__<tool>` limited to `[a-zA-Z0-9_-]` and 64 characters, unique within `used`.
    nonisolated static func uniqueName(prefix: String, tool: String, used: inout Set<String>) -> String {
        let raw = "\(prefix)__\(tool)"
        let clean = String(raw.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") ? $0 : "_" })
        var candidate = String(clean.prefix(64))
        var counter = 2
        while !used.insert(candidate).inserted {
            let suffix = "_\(counter)"
            candidate = String(clean.prefix(64 - suffix.count)) + suffix
            counter += 1
        }
        return candidate
    }
}
