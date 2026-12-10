import Foundation

/// Adapter: talks to an MCP server running as a child process (newline-delimited JSON-RPC on stdin/stdout).
/// No shell: `command` is resolved through the user's PATH plus the usual install locations and run with an
/// argument array. The child is spawned on the first `send` and terminated on `close()` and `deinit`.
final class MCPStdioTransport: MCPClientTransport, @unchecked Sendable {
    static let requestTimeout: TimeInterval = 30
    private static let stderrLimit = 16 * 1024

    private let command: String
    private let args: [String]
    private let extraEnvironment: [String: String]
    private let timeout: TimeInterval

    private let lock = NSLock()
    private var process: Process?
    private var stdin: FileHandle?
    private var started = false
    private var closed = false
    private var exitDetail: String?
    private var buffer = Data()
    private var stderrBytes = Data()
    private var pending: [String: CheckedContinuation<Data, Error>] = [:]

    init(command: String, args: [String], environment: [String: String], timeout: TimeInterval = MCPStdioTransport.requestTimeout) {
        self.command = command
        self.args = args
        self.extraEnvironment = environment
        self.timeout = timeout
        signal(SIGPIPE, SIG_IGN)
    }

    deinit { close() }

    /// The tail of what the child wrote to stderr (bounded), for diagnostics.
    var stderrLog: String { lock.withLock { String(decoding: stderrBytes, as: UTF8.self) } }

    // MARK: MCPClientTransport

    func send(_ request: Data) async throws -> Data? {
        try startIfNeeded()
        guard let key = MCPClientWire.idKey(of: request) else {
            try write(request)
            return nil
        }
        return try await withCheckedThrowingContinuation { continuation in
            let alreadyClosed: Error? = lock.withLock {
                if closed || exitDetail != nil { return MCPTransportError.closed(exitDetail ?? "") }
                pending[key] = continuation
                return nil
            }
            if let alreadyClosed {
                continuation.resume(throwing: alreadyClosed)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.fail(key, MCPTransportError.timeout)
            }
            do { try write(request) } catch { fail(key, error) }
        }
    }

    func close() {
        let (child, failed): (Process?, [CheckedContinuation<Data, Error>]) = lock.withLock {
            closed = true
            let waiting = Array(pending.values)
            pending.removeAll()
            let child = process
            process = nil
            return (child, waiting)
        }
        for continuation in failed { continuation.resume(throwing: MCPTransportError.closed("closed")) }
        try? stdin?.close()
        if let child, child.isRunning { child.terminate() }
    }

    // MARK: Process

    private func startIfNeeded() throws {
        let alreadyStarted: Bool = lock.withLock {
            if closed { return true }
            if started { return true }
            started = true
            return false
        }
        if alreadyStarted {
            if let detail = lock.withLock({ exitDetail }) { throw MCPTransportError.closed(detail) }
            if lock.withLock({ closed }) { throw MCPTransportError.closed("closed") }
            return
        }

        let environment = Self.environment(extra: extraEnvironment)
        guard let executable = Self.resolve(command, path: environment["PATH"] ?? "") else {
            lock.withLock { started = false }
            throw MCPTransportError.commandNotFound(command)
        }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: executable)
        child.arguments = args
        child.environment = environment
        child.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        child.standardInput = inPipe
        child.standardOutput = outPipe
        child.standardError = errPipe

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { self?.receive(data) }
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { self?.appendStderr(data) }
        }
        child.terminationHandler = { [weak self] finished in
            self?.processExited(status: finished.terminationStatus)
        }
        do {
            try child.run()
        } catch {
            lock.withLock { started = false }
            throw MCPTransportError.closed("could not start \(command): \(error.localizedDescription)")
        }
        lock.withLock {
            process = child
            stdin = inPipe.fileHandleForWriting
        }
    }

    private func write(_ message: Data) throws {
        guard let handle = lock.withLock({ stdin }) else { throw MCPTransportError.closed(lock.withLock { exitDetail } ?? "") }
        var line = message
        line.append(0x0A)
        do { try handle.write(contentsOf: line) } catch { throw MCPTransportError.closed("write failed") }
    }

    private func receive(_ data: Data) {
        var lines: [Data] = []
        lock.withLock {
            buffer.append(data)
            while let newline = buffer.firstIndex(of: 0x0A) {
                lines.append(buffer.subdata(in: buffer.startIndex..<newline))
                buffer.removeSubrange(buffer.startIndex...newline)
            }
        }
        for line in lines where !line.isEmpty {
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  object["method"] == nil, // server requests and notifications are not answers
                  let key = MCPClientWire.idKey(object["id"]) else { continue }
            let continuation = lock.withLock { pending.removeValue(forKey: key) }
            continuation?.resume(returning: line)
        }
    }

    private func appendStderr(_ data: Data) {
        lock.withLock {
            stderrBytes.append(data)
            if stderrBytes.count > Self.stderrLimit { stderrBytes = stderrBytes.suffix(Self.stderrLimit) }
        }
    }

    private func processExited(status: Int32) {
        let tail = String(decoding: lock.withLock { stderrBytes }, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines).suffix(300)
        let detail = "the process exited with status \(status)" + (tail.isEmpty ? "" : ": \(tail)")
        let waiting: [CheckedContinuation<Data, Error>] = lock.withLock {
            if exitDetail == nil { exitDetail = detail }
            stdin = nil
            let all = Array(pending.values)
            pending.removeAll()
            return all
        }
        for continuation in waiting { continuation.resume(throwing: MCPTransportError.closed(detail)) }
    }

    private func fail(_ key: String, _ error: Error) {
        let continuation = lock.withLock { pending.removeValue(forKey: key) }
        continuation?.resume(throwing: error)
    }

    // MARK: PATH

    private static let extraPaths = ["/opt/homebrew/bin", "/usr/local/bin", "~/.local/bin", "~/.cargo/bin", "~/.bun/bin",
                                     "/usr/bin", "/bin", "/usr/sbin", "/sbin"]

    /// Process environment + the server secrets, with PATH widened (apps started from Finder have a short one).
    static func environment(extra: [String: String], base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        for (key, value) in extra { env[key] = value }
        let current = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        var seen = Set<String>()
        env["PATH"] = (current + extraPaths.map { ($0 as NSString).expandingTildeInPath })
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .joined(separator: ":")
        return env
    }

    static func resolve(_ command: String, path: String) -> String? {
        let name = (command.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
        guard !name.isEmpty else { return nil }
        let fileManager = FileManager.default
        if name.contains("/") { return fileManager.isExecutableFile(atPath: name) ? name : nil }
        for directory in path.split(separator: ":") {
            let candidate = "\(directory)/\(name)"
            if fileManager.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }
}
