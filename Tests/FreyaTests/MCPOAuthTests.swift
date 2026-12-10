import XCTest

final class MCPOAuthWireTests: XCTestCase {
    func testChallengeReadsResourceMetadataAndScope() {
        let header = #"Bearer realm="mcp", resource_metadata="https://mcp.example.com/.well-known/oauth-protected-resource", scope="read write""#
        let challenge = MCPAuthChallenge.parse(header)
        XCTAssertEqual(challenge.resourceMetadata, "https://mcp.example.com/.well-known/oauth-protected-resource")
        XCTAssertEqual(challenge.scope, "read write")
    }

    func testChallengeWithoutParametersIsEmpty() {
        XCTAssertEqual(MCPAuthChallenge.parse("Bearer"), MCPAuthChallenge())
        XCTAssertEqual(MCPAuthChallenge.parse(""), MCPAuthChallenge())
    }

    func testProtectedResourceURLsTryThePathFirst() {
        let urls = MCPOAuthWire.protectedResourceURLs(for: URL(string: "https://example.com/public/mcp")!).map(\.absoluteString)
        XCTAssertEqual(urls, ["https://example.com/.well-known/oauth-protected-resource/public/mcp",
                              "https://example.com/.well-known/oauth-protected-resource"])
        let root = MCPOAuthWire.protectedResourceURLs(for: URL(string: "https://example.com/")!).map(\.absoluteString)
        XCTAssertEqual(root, ["https://example.com/.well-known/oauth-protected-resource"])
    }

    func testAuthorizationServerMetadataOrderForIssuersWithAndWithoutPath() {
        let withPath = MCPOAuthWire.authorizationServerMetadataURLs(issuer: URL(string: "https://auth.example.com/tenant1")!)
        XCTAssertEqual(withPath.map(\.absoluteString), [
            "https://auth.example.com/.well-known/oauth-authorization-server/tenant1",
            "https://auth.example.com/.well-known/openid-configuration/tenant1",
            "https://auth.example.com/tenant1/.well-known/openid-configuration"])
        let plain = MCPOAuthWire.authorizationServerMetadataURLs(issuer: URL(string: "https://auth.example.com")!)
        XCTAssertEqual(plain.map(\.absoluteString), [
            "https://auth.example.com/.well-known/oauth-authorization-server",
            "https://auth.example.com/.well-known/openid-configuration"])
    }

    func testCanonicalResourceLowercasesAndDropsFragmentAndSlash() {
        XCTAssertEqual(MCPOAuthWire.canonicalResource("HTTPS://MCP.Example.com/mcp#frag"), "https://mcp.example.com/mcp")
        XCTAssertEqual(MCPOAuthWire.canonicalResource("https://mcp.example.com/"), "https://mcp.example.com")
    }

    func testOnlyHTTPSOrLocalEndpointsAreAllowed() {
        XCTAssertTrue(MCPOAuthWire.isAllowedEndpoint("https://auth.example.com/token"))
        XCTAssertTrue(MCPOAuthWire.isAllowedEndpoint("http://localhost:9000/token"))
        XCTAssertFalse(MCPOAuthWire.isAllowedEndpoint("http://auth.example.com/token"))
        XCTAssertFalse(MCPOAuthWire.isAllowedEndpoint("javascript:alert(1)"))
    }

    func testAuthorizationURLCarriesPKCEStateAndResource() throws {
        let url = try XCTUnwrap(MCPOAuthWire.authorizationURL(
            endpoint: "https://auth.example.com/authorize", clientID: "abc", redirectURI: "http://127.0.0.1:5000/callback",
            state: "s1", challenge: "c1", scope: "read", resource: "https://mcp.example.com"))
        let items = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(items["code_challenge_method"], "S256")
        XCTAssertEqual(items["code_challenge"], "c1")
        XCTAssertEqual(items["state"], "s1")
        XCTAssertEqual(items["resource"], "https://mcp.example.com")
        XCTAssertEqual(items["redirect_uri"], "http://127.0.0.1:5000/callback")
        XCTAssertEqual(items["scope"], "read")
    }

    func testTokenSetKeepsTheOldRefreshTokenWhenTheAnswerOmitsIt() throws {
        let previous = OAuthTokenSet(accessToken: "old", refreshToken: "r1", expiresAt: nil, clientID: "c", clientSecret: nil,
                                     issuer: "https://a", tokenEndpoint: "https://a/token", resource: "https://m")
        let data = Data(#"{"access_token":"new","expires_in":3600}"#.utf8)
        let now = Date(timeIntervalSince1970: 1000)
        let updated = try MCPOAuthWire.tokenSet(from: data, now: now, client: ("c", nil), issuer: "https://a",
                                                tokenEndpoint: "https://a/token", resource: "https://m", previous: previous)
        XCTAssertEqual(updated.accessToken, "new")
        XCTAssertEqual(updated.refreshToken, "r1")
        XCTAssertEqual(updated.expiresAt, now.addingTimeInterval(3600))
        XCTAssertFalse(updated.needsRefresh(now: now))
        XCTAssertTrue(updated.needsRefresh(now: now.addingTimeInterval(3560)))
    }

    func testScopeFallsBackFromTheChallengeToTheResourceToTheServer() {
        XCTAssertEqual(MCPOAuthWire.scope(challenge: "a b", resource: ["x"], server: ["y"]), "a b")
        XCTAssertEqual(MCPOAuthWire.scope(challenge: nil, resource: ["chat:write", "users:read"], server: ["y"]), "chat:write users:read")
        XCTAssertEqual(MCPOAuthWire.scope(challenge: nil, resource: [], server: ["y"]), "y")
        XCTAssertNil(MCPOAuthWire.scope(challenge: nil, resource: [], server: nil))
    }

    func testResourceIdentifierUsesTheDeclaredOneOnlyWhenItCoversTheServer() {
        XCTAssertEqual(MCPOAuthWire.resourceIdentifier(declared: "https://mcp.slack.com", serverURL: "https://mcp.slack.com/mcp"),
                       "https://mcp.slack.com")
        XCTAssertEqual(MCPOAuthWire.resourceIdentifier(declared: "https://evil.example", serverURL: "https://mcp.slack.com/mcp"),
                       "https://mcp.slack.com/mcp")
        XCTAssertEqual(MCPOAuthWire.resourceIdentifier(declared: nil, serverURL: "https://mcp.slack.com/mcp/"),
                       "https://mcp.slack.com/mcp")
    }

    func testTokenErrorsAreReported() {
        let data = Data(#"{"error":"invalid_grant","error_description":"expired"}"#.utf8)
        XCTAssertThrowsError(try MCPOAuthWire.tokenSet(from: data, now: Date(), client: ("c", nil), issuer: "i",
                                                       tokenEndpoint: "t", resource: "r", previous: nil)) {
            XCTAssertEqual($0 as? MCPOAuthError, .tokenRequestFailed("expired"))
        }
    }
}

@MainActor
final class MCPClientSessionOAuthTests: XCTestCase {
    private let server = MCPServerConfig(name: "Remote", transport: .http(url: "https://mcp.example.com/mcp"))

    /// A server that answers 401 until the user has signed in.
    private func makeSession(auth: InMemoryMCPAuth, registry: AIToolRegistry, secrets: InMemoryKeyedSecretStore) -> MCPClientSession {
        MCPClientSession(registry: registry, secrets: secrets, auth: auth) { _, _ in
            let fake = FakeMCPTransport(tools: [.init(name: "read", readOnlyHint: true)])
            if !auth.isSignedIn(serverID: self.server.id) {
                fake.failure = MCPTransportError.unauthorized("Bearer resource_metadata=\"https://x\"")
            }
            return fake
        }
    }

    func testA401SetsSignInRequiredWithoutOpeningTheBrowser() async {
        let auth = InMemoryMCPAuth()
        let session = makeSession(auth: auth, registry: AIToolRegistry(), secrets: InMemoryKeyedSecretStore())
        await session.apply(servers: [server], enabled: true)
        XCTAssertEqual(session.status(of: server.id), .signInRequired)
        XCTAssertTrue(auth.signInCalls.isEmpty)
    }

    func testSigningInConnectsThatServerAndRegistersItsTools() async {
        let auth = InMemoryMCPAuth()
        let registry = AIToolRegistry()
        let session = makeSession(auth: auth, registry: registry, secrets: InMemoryKeyedSecretStore())
        await session.apply(servers: [server], enabled: true)

        await session.signIn(server)

        XCTAssertEqual(auth.signInCalls, [server.id])
        XCTAssertEqual(session.status(of: server.id), .connected(toolCount: 1))
        XCTAssertEqual(registry.tools.map(\.name), ["remote__read"])
        XCTAssertTrue(session.isSignedIn(server.id))
    }

    func testAFailedSignInShowsTheReason() async {
        let auth = InMemoryMCPAuth()
        auth.signInError = MCPOAuthError.needsClientID
        let session = makeSession(auth: auth, registry: AIToolRegistry(), secrets: InMemoryKeyedSecretStore())
        await session.signIn(server)
        XCTAssertEqual(session.status(of: server.id), .failed(MCPOAuthError.needsClientID.errorDescription ?? ""))
    }

    func testSignOutAndRemoveForgetTheTokens() async {
        let auth = InMemoryMCPAuth()
        let session = makeSession(auth: auth, registry: AIToolRegistry(), secrets: InMemoryKeyedSecretStore())
        await session.signIn(server)
        session.signOut(server)
        XCTAssertFalse(session.isSignedIn(server.id))
        XCTAssertEqual(session.status(of: server.id), .signInRequired)

        await session.signIn(server)
        session.removeServer(id: server.id)
        XCTAssertFalse(auth.isSignedIn(serverID: server.id))
    }
}

@MainActor
final class MCPOAuthClientConfigTests: XCTestCase {
    func testServersSavedBeforeOAuthSettingsStillDecode() throws {
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00CF4FC964FF","name":"Slack","transport":{"http":{"url":"https://mcp.slack.com/mcp"}},"isEnabled":true}"#
        let config = try JSONDecoder().decode(MCPServerConfig.self, from: Data(old.utf8))
        XCTAssertNil(config.oauth)
        XCTAssertEqual(config.name, "Slack")
    }

    func testPreRegisteredClientRoundTripsAndReachesTheSignIn() async throws {
        let server = MCPServerConfig(name: "Slack", transport: .http(url: "https://mcp.slack.com/mcp"),
                                     oauth: .init(clientID: "123.456", callbackPort: 8765))
        let decoded = try JSONDecoder().decode(MCPServerConfig.self, from: JSONEncoder().encode(server))
        XCTAssertEqual(decoded.oauth, .init(clientID: "123.456", callbackPort: 8765))

        let auth = InMemoryMCPAuth()
        let session = MCPClientSession(registry: AIToolRegistry(), secrets: InMemoryKeyedSecretStore(), auth: auth) { _, _ in
            FakeMCPTransport()
        }
        await session.signIn(server)
        XCTAssertEqual(auth.clients[server.id], .init(clientID: "123.456", callbackPort: 8765))
    }

    func testClientSecretIsKeptApartAndRemovedWithTheServer() async throws {
        let secrets = InMemoryKeyedSecretStore()
        let session = MCPClientSession(registry: AIToolRegistry(), secrets: secrets, auth: InMemoryMCPAuth()) { _, _ in FakeMCPTransport() }
        let id = UUID()
        try session.setOAuthClientSecret("s3cret", for: id)
        XCTAssertEqual(secrets.secret(for: MCPOAuthWire.clientSecretKey(id)), "s3cret")
        XCTAssertTrue(session.secretKeys(for: id).isEmpty) // not mixed with the headers
        session.removeServer(id: id)
        XCTAssertNil(secrets.secret(for: MCPOAuthWire.clientSecretKey(id)))
    }
}
