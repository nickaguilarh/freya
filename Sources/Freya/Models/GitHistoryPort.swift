import Foundation

struct GitCommit: Equatable, Sendable {
    /// Abbreviated hash.
    var hash: String
    var author: String
    var date: Date
    var subject: String
}

enum GitHistoryError: LocalizedError, Equatable {
    case notARepository(String)
    case failed(String)
    case timedOut

    var errorDescription: String? {
        switch self {
        case .notARepository(let path): return "'\(path)' does not exist or is not a git repository."
        case .failed(let message): return "git failed: \(message)"
        case .timedOut: return "git took too long and was stopped."
        }
    }
}

/// Port: read-only access to commit history. Nothing here can change a repository.
protocol GitHistoryPort: Sendable {
    /// Newest first, at most `limit` commits, between `since` and `until` (now when `nil`).
    func commits(repoPath: String, since: Date, until: Date?, author: String?, limit: Int) async throws -> [GitCommit]
}

/// Fake for tests and `--debug-*` runs.
final class InMemoryGitHistory: GitHistoryPort, @unchecked Sendable {
    private let lock = NSLock()
    private var byPath: [String: [GitCommit]]
    private var requests: [(path: String, since: Date, author: String?, limit: Int)] = []

    init(commits: [String: [GitCommit]] = [:]) { byPath = commits }

    var recordedRequests: [(path: String, since: Date, author: String?, limit: Int)] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    func commits(repoPath: String, since: Date, until: Date?, author: String?, limit: Int) async throws -> [GitCommit] {
        try find(repoPath, since, until, author, limit)
    }

    private func find(_ repoPath: String, _ since: Date, _ until: Date?, _ author: String?, _ limit: Int) throws -> [GitCommit] {
        lock.lock()
        defer { lock.unlock() }
        requests.append((repoPath, since, author, limit))
        guard let all = byPath[repoPath] else { throw GitHistoryError.notARepository(repoPath) }
        let filtered = all.filter { commit in
            commit.date >= since && (until.map { commit.date <= $0 } ?? true)
                && (author.map { commit.author.range(of: $0, options: .caseInsensitive) != nil } ?? true)
        }
        return Array(filtered.sorted { $0.date > $1.date }.prefix(limit))
    }
}
