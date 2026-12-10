import XCTest

final class GitCLIHistoryTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("freya-git-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    @discardableResult
    private func git(_ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory.path, "-c", "user.name=Tester", "-c", "user.email=t@example.com",
                             "-c", "commit.gpgsign=false"] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    func testReadsBackTwoCommits() async throws {
        XCTAssertEqual(try git(["init", "-q"]), 0)
        for (index, subject) in ["first change", "second change"].enumerated() {
            try "\(index)".write(to: directory.appendingPathComponent("f\(index).txt"), atomically: true, encoding: .utf8)
            XCTAssertEqual(try git(["add", "."]), 0)
            XCTAssertEqual(try git(["commit", "-q", "-m", subject]), 0)
        }
        let adapter = GitCLIHistory()
        let since = Date().addingTimeInterval(-3600)
        let commits = try await adapter.commits(repoPath: directory.path, since: since, until: nil, author: nil, limit: 10)
        XCTAssertEqual(commits.map(\.subject), ["second change", "first change"])
        XCTAssertEqual(commits.first?.author, "Tester")
        XCTAssertFalse(commits.first?.hash.isEmpty ?? true)

        let limited = try await adapter.commits(repoPath: directory.path, since: since, until: nil, author: "tester", limit: 1)
        XCTAssertEqual(limited.count, 1)
        let other = try await adapter.commits(repoPath: directory.path, since: since, until: nil, author: "nobody", limit: 10)
        XCTAssertTrue(other.isEmpty)
        let future = try await adapter.commits(repoPath: directory.path, since: Date().addingTimeInterval(3600), until: nil, author: nil, limit: 10)
        XCTAssertTrue(future.isEmpty)
    }

    func testRejectsPathsThatAreNotRepositories() async {
        let adapter = GitCLIHistory()
        for path in [directory.path, directory.appendingPathComponent("missing").path] {
            do {
                _ = try await adapter.commits(repoPath: path, since: .distantPast, until: nil, author: nil, limit: 5)
                XCTFail("expected an error for \(path)")
            } catch {
                XCTAssertEqual(error as? GitHistoryError, .notARepository(path))
            }
        }
    }
}
