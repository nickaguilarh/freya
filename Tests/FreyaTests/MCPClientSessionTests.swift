import XCTest

@MainActor
final class MCPClientSessionTests: XCTestCase {
    private func makeSession(_ transports: [UUID: FakeMCPTransport], registry: AIToolRegistry,
                             secrets: InMemoryKeyedSecretStore? = nil,
                             seen: Box? = nil) -> MCPClientSession {
        MCPClientSession(registry: registry, secrets: secrets ?? InMemoryKeyedSecretStore()) { config, env in
            seen?.env[config.id] = env
            return transports[config.id] ?? FakeMCPTransport()
        }
    }

    final class Box { var env: [UUID: [String: String]] = [:] }

    private func server(_ name: String) -> MCPServerConfig {
        MCPServerConfig(name: name, transport: .stdio(command: "x", args: []))
    }

    func testConnectRegistersNamespacedToolsAndMapsReadOnly() async {
        let slack = server("Slack")
        let fake = FakeMCPTransport(tools: [.init(name: "read", readOnlyHint: true), .init(name: "post")])
        let registry = AIToolRegistry()
        let session = makeSession([slack.id: fake], registry: registry)

        await session.apply(servers: [slack], enabled: true)

        XCTAssertEqual(session.status(of: slack.id), .connected(toolCount: 2))
        XCTAssertEqual(registry.tools.map(\.name), ["slack__read", "slack__post"])
        XCTAssertEqual(registry.tools.map(\.readOnly), [true, false])
        XCTAssertEqual(registry.groups.map(\.title), ["Slack"])
        XCTAssertEqual(fake.methods, ["initialize", "notifications/initialized", "tools/list"])
    }

    func testCallsForwardWithTheOriginalName() async {
        let slack = server("Slack")
        let fake = FakeMCPTransport(tools: [.init(name: "post")])
        let registry = AIToolRegistry()
        let session = makeSession([slack.id: fake], registry: registry)
        await session.apply(servers: [slack], enabled: true)

        let result = await registry.call(name: "slack__post", argumentsJSON: #"{"text":"hi"}"#)

        XCTAssertEqual(result, .ok("ok:post"))
        XCTAssertEqual(fake.calls.first?.name, "post")
        XCTAssertEqual(fake.calls.first?.arguments["text"] as? String, "hi")
    }

    func testPaginatedToolListsAreFullyLoaded() async {
        let slack = server("Slack")
        let fake = FakeMCPTransport(tools: (1...5).map { .init(name: "t\($0)") })
        fake.pageSize = 2
        let session = makeSession([slack.id: fake], registry: AIToolRegistry())
        await session.apply(servers: [slack], enabled: true)
        XCTAssertEqual(session.status(of: slack.id), .connected(toolCount: 5))
    }

    func testOneFailingServerDoesNotAffectTheOthers() async {
        let bad = server("Bad"), good = server("Good")
        let badFake = FakeMCPTransport()
        badFake.failInitialize = true
        let goodFake = FakeMCPTransport(tools: [.init(name: "ping")])
        let registry = AIToolRegistry()
        let session = makeSession([bad.id: badFake, good.id: goodFake], registry: registry)

        await session.apply(servers: [bad, good], enabled: true)

        XCTAssertEqual(session.status(of: bad.id), .failed("init refused"))
        XCTAssertEqual(session.status(of: good.id), .connected(toolCount: 1))
        XCTAssertEqual(registry.tools.map(\.name), ["good__ping"])
        XCTAssertTrue(badFake.isClosed)
    }

    func testDisablingOrRemovingUnregistersAndCloses() async {
        let slack = server("Slack")
        let fake = FakeMCPTransport(tools: [.init(name: "post")])
        let registry = AIToolRegistry()
        let session = makeSession([slack.id: fake], registry: registry)
        await session.apply(servers: [slack], enabled: true)

        var off = slack
        off.isEnabled = false
        await session.apply(servers: [off], enabled: true)
        XCTAssertTrue(registry.tools.isEmpty)
        XCTAssertTrue(fake.isClosed)
        XCTAssertEqual(session.status(of: slack.id), .idle)

        await session.apply(servers: [slack], enabled: false) // master switch off
        XCTAssertTrue(registry.tools.isEmpty)
    }

    func testApplyKeepsAnExistingConnection() async {
        let slack = server("Slack")
        let fake = FakeMCPTransport(tools: [.init(name: "post")])
        let session = makeSession([slack.id: fake], registry: AIToolRegistry())
        await session.apply(servers: [slack], enabled: true)
        await session.apply(servers: [slack], enabled: true)
        XCTAssertEqual(fake.methods.filter { $0 == "initialize" }.count, 1)
    }

    func testTestDoesNotRegisterAndCloses() async {
        let slack = server("Slack")
        let fake = FakeMCPTransport(tools: [.init(name: "a"), .init(name: "b")])
        let registry = AIToolRegistry()
        let session = makeSession([slack.id: fake], registry: registry)

        let status = await session.test(slack)

        XCTAssertEqual(status, .connected(toolCount: 2))
        XCTAssertEqual(session.lastTestTools, ["slack__a", "slack__b"])
        XCTAssertTrue(registry.tools.isEmpty)
        XCTAssertTrue(fake.isClosed)
    }

    func testADeadConnectionIsRetriedOnce() async {
        let slack = server("Slack")
        let first = FakeMCPTransport(tools: [.init(name: "post")])
        let second = FakeMCPTransport(tools: [.init(name: "post")])
        var made = 0
        let registry = AIToolRegistry()
        let session = MCPClientSession(registry: registry, secrets: InMemoryKeyedSecretStore()) { _, _ in
            made += 1
            return made == 1 ? first : second
        }
        await session.apply(servers: [slack], enabled: true)
        first.kill()

        let result = await registry.call(name: "slack__post", argumentsJSON: "{}")

        XCTAssertEqual(result, .ok("ok:post"))
        XCTAssertEqual(made, 2)
        XCTAssertEqual(second.calls.count, 1)
    }

    func testSecretsAreStoredAsOneJSONAndOnlyKeysAreExposed() async throws {
        let slack = server("Slack")
        let secrets = InMemoryKeyedSecretStore()
        let seen = Box()
        let session = makeSession([slack.id: FakeMCPTransport()], registry: AIToolRegistry(), secrets: secrets, seen: seen)

        try session.setSecrets(["TOKEN": "s3cret", "A": "b"], for: slack.id)
        XCTAssertEqual(session.secretKeys(for: slack.id), ["A", "TOKEN"])
        await session.apply(servers: [slack], enabled: true)
        XCTAssertEqual(seen.env[slack.id], ["TOKEN": "s3cret", "A": "b"])

        session.removeServer(id: slack.id)
        XCTAssertNil(secrets.secret(for: slack.id.uuidString))
        XCTAssertEqual(session.secretKeys(for: slack.id), [])
    }
}
