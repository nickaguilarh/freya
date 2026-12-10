import Foundation

/// Adapter: reads history with `/usr/bin/git -C <path> log`. Arguments go as an array (no shell),
/// only `log` is ever run, with a timeout and an output cap.
struct GitCLIHistory: GitHistoryPort {
    static let timeout: TimeInterval = 10
    static let maxOutputBytes = 512 * 1024
    private static let separator = "\u{1F}"

    var gitPath = "/usr/bin/git"

    func commits(repoPath: String, since: Date, until: Date?, author: String?, limit: Int) async throws -> [GitCommit] {
        let url = URL(fileURLWithPath: repoPath).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue,
              FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path) else {
            throw GitHistoryError.notARepository(repoPath)
        }
        let seconds = { (date: Date) in String(Int(date.timeIntervalSince1970)) }
        var arguments = ["-C", url.path, "log", "--no-color", "--no-merges",
                         "--max-count=\(max(1, min(limit, 1000)))", "--since=@\(seconds(since))",
                         "--format=%h\(Self.separator)%an\(Self.separator)%at\(Self.separator)%s"]
        if let until { arguments.append("--until=@\(seconds(until))") }
        if let author, !author.isEmpty { arguments += ["--author=\(author)", "-i"] }
        let output = try await Self.run(gitPath, arguments)
        return output.split(separator: "\n").compactMap { line in
            let parts = line.components(separatedBy: Self.separator)
            guard parts.count >= 4, let epoch = TimeInterval(parts[2]) else { return nil }
            return GitCommit(hash: parts[0], author: parts[1], date: Date(timeIntervalSince1970: epoch),
                             subject: parts[3...].joined(separator: Self.separator))
        }
    }

    private static func run(_ executable: String, _ arguments: [String]) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                process.environment = ["LC_ALL": "C", "GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0"]
                let out = Pipe(), err = Pipe()
                process.standardOutput = out
                process.standardError = err
                process.standardInput = FileHandle.nullDevice
                do { try process.run() } catch {
                    continuation.resume(throwing: GitHistoryError.failed(error.localizedDescription))
                    return
                }
                var timedOut = false
                let timer = DispatchWorkItem { timedOut = true; process.terminate() }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
                // Read until EOF, keeping at most the cap, so a huge log can neither block nor fill memory.
                var data = Data()
                while true {
                    let chunk = out.fileHandleForReading.availableData
                    if chunk.isEmpty { break }
                    if data.count < maxOutputBytes { data.append(chunk.prefix(maxOutputBytes - data.count)) }
                }
                process.waitUntilExit()
                timer.cancel()
                if timedOut {
                    continuation.resume(throwing: GitHistoryError.timedOut)
                } else if process.terminationStatus != 0 {
                    let message = String(decoding: err.fileHandleForReading.readDataToEndOfFile().prefix(500), as: UTF8.self)
                    continuation.resume(throwing: GitHistoryError.failed(message.trimmingCharacters(in: .whitespacesAndNewlines)))
                } else {
                    continuation.resume(returning: String(decoding: data, as: UTF8.self))
                }
            }
        }
    }
}
