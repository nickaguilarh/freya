import Foundation

// OAuth 2.1 / OIDC sign-in for HTTP MCP servers (MCP authorization spec): pure types and parsing here,
// the browser, the loopback listener and hashing in `Integrations/MCPOAuthManager`.

/// What a 401 from the MCP server asked for (`WWW-Authenticate: Bearer resource_metadata="...", scope="..."`).
struct MCPAuthChallenge: Equatable, Sendable {
    var resourceMetadata: String?
    var scope: String?

    static func parse(_ header: String) -> MCPAuthChallenge {
        var challenge = MCPAuthChallenge()
        // key="value" or key=value pairs, separated by commas or spaces.
        var rest = Substring(header)
        while let equals = rest.firstIndex(of: "=") {
            let key = rest[..<equals].split(whereSeparator: { $0 == " " || $0 == "," }).last.map(String.init)?.lowercased() ?? ""
            var value = rest[rest.index(after: equals)...]
            let parsed: String
            if value.first == "\"" {
                value = value.dropFirst()
                guard let end = value.firstIndex(of: "\"") else { break }
                parsed = String(value[..<end])
                rest = value[value.index(after: end)...]
            } else {
                let end = value.firstIndex(where: { $0 == "," || $0 == " " }) ?? value.endIndex
                parsed = String(value[..<end])
                rest = value[end...]
            }
            if key == "resource_metadata" { challenge.resourceMetadata = parsed }
            if key == "scope" { challenge.scope = parsed }
        }
        return challenge
    }
}

/// The subset of RFC 8414 / OpenID Connect discovery metadata the client uses.
struct OAuthServerMetadata: Decodable, Equatable, Sendable {
    var issuer: String
    var authorizationEndpoint: String
    var tokenEndpoint: String
    var registrationEndpoint: String?
    var codeChallengeMethodsSupported: [String]?
    var issuerParameterSupported: Bool?
    var scopesSupported: [String]?

    private enum CodingKeys: String, CodingKey {
        case issuer
        case authorizationEndpoint = "authorization_endpoint"
        case tokenEndpoint = "token_endpoint"
        case registrationEndpoint = "registration_endpoint"
        case codeChallengeMethodsSupported = "code_challenge_methods_supported"
        case issuerParameterSupported = "authorization_response_iss_parameter_supported"
        case scopesSupported = "scopes_supported"
    }
}

/// Tokens and the client they were issued to, stored as one Keychain secret per server.
struct OAuthTokenSet: Codable, Equatable, Sendable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date?
    var clientID: String
    var clientSecret: String?
    var issuer: String
    var tokenEndpoint: String
    var resource: String

    /// True when the access token is expired or about to be.
    func needsRefresh(now: Date, skew: TimeInterval = 60) -> Bool {
        guard let expiresAt else { return false }
        return now.addingTimeInterval(skew) >= expiresAt
    }
}

enum MCPOAuthError: LocalizedError, Equatable {
    case notRequired
    case noAuthorizationServer
    case metadataNotFound
    case insecureEndpoint(String)
    case pkceUnsupported
    case needsClientID
    case portInUse(Int)
    case registrationFailed(String)
    case denied(String)
    case stateMismatch
    case issuerMismatch
    case timedOut
    case tokenRequestFailed(String)

    var errorDescription: String? {
        switch self {
        case .notRequired: return "This server did not ask for a sign-in."
        case .noAuthorizationServer: return "The server did not say which authorization server to use."
        case .metadataNotFound: return "Could not find the authorization server's settings."
        case .insecureEndpoint(let url): return "Refusing an insecure endpoint: \(url)"
        case .pkceUnsupported: return "The authorization server does not support PKCE (S256), so Freya will not sign in."
        case .needsClientID: return "This server does not allow automatic registration. Add its OAuth client id (and callback port) in the server settings."
        case .portInUse(let port): return "Port \(port) is busy. Close what is using it (another sign-in?) and try again."
        case .registrationFailed(let detail): return "Could not register Freya with the server: \(detail)"
        case .denied(let detail): return "Sign-in was not completed: \(detail)"
        case .stateMismatch: return "The sign-in answer did not match the request. Try again."
        case .issuerMismatch: return "The sign-in answer came from an unexpected server."
        case .timedOut: return "Sign-in timed out."
        case .tokenRequestFailed(let detail): return "The server refused the sign-in: \(detail)"
        }
    }
}

enum MCPOAuthWire {
    /// Keychain key of the client secret of a pre-registered OAuth client (separate from the tokens).
    static func clientSecretKey(_ id: UUID) -> String { "\(id.uuidString).oauth-client" }

    /// Same rule as the transport: https anywhere, plain http only for localhost.
    static func isAllowedEndpoint(_ text: String) -> Bool {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return false }
        if scheme == "https" { return true }
        return scheme == "http" && (host == "localhost" || host == "127.0.0.1" || host == "::1")
    }

    /// Canonical resource URI (RFC 8707): lowercase scheme and host, no fragment, no trailing slash.
    static func canonicalResource(_ text: String) -> String? {
        guard var parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = parts.scheme, let host = parts.host else { return nil }
        parts.scheme = scheme.lowercased()
        parts.host = host.lowercased()
        parts.fragment = nil
        var result = parts.string ?? text
        if result.hasSuffix("/") { result.removeLast() }
        return result
    }

    /// The scope to request: the one the 401 named, else all the resource advertises, else the server's own list.
    /// Some servers (Slack) refuse a request with no scope at all.
    static func scope(challenge: String?, resource: [String], server: [String]?) -> String? {
        if let challenge, !challenge.isEmpty { return challenge }
        if !resource.isEmpty { return resource.joined(separator: " ") }
        let fallback = server ?? []
        return fallback.isEmpty ? nil : fallback.joined(separator: " ")
    }

    /// The resource identifier to send (RFC 8707): the one the server's metadata declares when it covers
    /// the MCP URL (`https://mcp.slack.com` for `https://mcp.slack.com/mcp`), else the URL itself.
    static func resourceIdentifier(declared: String?, serverURL: String) -> String? {
        guard let server = canonicalResource(serverURL) else { return nil }
        guard let declared, let canonical = canonicalResource(declared),
              server == canonical || server.hasPrefix(canonical + "/") else { return server }
        return canonical
    }

    /// Where to look for the protected resource metadata when the 401 did not say (path first, then root).
    static func protectedResourceURLs(for server: URL) -> [URL] {
        guard var parts = URLComponents(url: server, resolvingAgainstBaseURL: false) else { return [] }
        parts.query = nil
        parts.fragment = nil
        let path = parts.path == "/" ? "" : parts.path
        var urls: [URL] = []
        if !path.isEmpty {
            parts.path = "/.well-known/oauth-protected-resource" + path
            parts.url.map { urls.append($0) }
        }
        parts.path = "/.well-known/oauth-protected-resource"
        parts.url.map { urls.append($0) }
        return urls
    }

    /// RFC 8414 then OpenID Connect discovery, in the order the spec requires.
    static func authorizationServerMetadataURLs(issuer: URL) -> [URL] {
        guard var parts = URLComponents(url: issuer, resolvingAgainstBaseURL: false) else { return [] }
        let path = parts.path == "/" ? "" : parts.path
        var urls: [URL] = []
        func add(_ newPath: String) {
            parts.path = newPath
            parts.url.map { urls.append($0) }
        }
        add("/.well-known/oauth-authorization-server" + path)
        add("/.well-known/openid-configuration" + path)
        if !path.isEmpty { add(path + "/.well-known/openid-configuration") }
        return urls
    }

    static func formBody(_ pairs: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let text = pairs.map { key, value in
            "\(key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }.joined(separator: "&")
        return Data(text.utf8)
    }

    static func authorizationURL(endpoint: String, clientID: String, redirectURI: String, state: String, challenge: String,
                                 scope: String?, resource: String) -> URL? {
        guard var parts = URLComponents(string: endpoint) else { return nil }
        var items = parts.queryItems ?? []
        items += [URLQueryItem(name: "response_type", value: "code"),
                  URLQueryItem(name: "client_id", value: clientID),
                  URLQueryItem(name: "redirect_uri", value: redirectURI),
                  URLQueryItem(name: "state", value: state),
                  URLQueryItem(name: "code_challenge", value: challenge),
                  URLQueryItem(name: "code_challenge_method", value: "S256"),
                  URLQueryItem(name: "resource", value: resource)]
        if let scope, !scope.isEmpty { items.append(URLQueryItem(name: "scope", value: scope)) }
        parts.queryItems = items
        return parts.url
    }

    /// Dynamic client registration body (RFC 7591) for a native app with a loopback redirect.
    static func registrationBody(redirectURI: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "client_name": "Freya",
            "redirect_uris": [redirectURI],
            "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"],
            "token_endpoint_auth_method": "none",
            "application_type": "native"
        ] as [String: Any])
    }

    /// Reads a token endpoint answer. `previous` supplies what a refresh answer may leave out.
    static func tokenSet(from data: Data, now: Date, client: (id: String, secret: String?), issuer: String,
                         tokenEndpoint: String, resource: String, previous: OAuthTokenSet?) throws -> OAuthTokenSet {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MCPOAuthError.tokenRequestFailed("unreadable answer")
        }
        if let error = object["error"] as? String {
            throw MCPOAuthError.tokenRequestFailed((object["error_description"] as? String) ?? error)
        }
        guard let access = object["access_token"] as? String, !access.isEmpty else {
            throw MCPOAuthError.tokenRequestFailed("no access token")
        }
        let lifetime = (object["expires_in"] as? Double) ?? (object["expires_in"] as? Int).map(Double.init)
        return OAuthTokenSet(accessToken: access,
                             refreshToken: (object["refresh_token"] as? String) ?? previous?.refreshToken,
                             expiresAt: lifetime.map { now.addingTimeInterval($0) },
                             clientID: client.id, clientSecret: client.secret,
                             issuer: issuer, tokenEndpoint: tokenEndpoint, resource: resource)
    }
}

/// Port: signs in to MCP servers that use OAuth and hands out access tokens. Tokens live in the Keychain
/// (key `<server id>.oauth`). The browser only opens from `signIn`; everything else refreshes silently.
@MainActor
protocol MCPOAuthAuthorizing: AnyObject {
    /// Opens the browser, waits for the user and stores the tokens. Throws `MCPOAuthError`.
    func signIn(serverID: UUID, url: String, client: MCPServerConfig.OAuthClient?) async throws
    func signOut(serverID: UUID)
    func isSignedIn(serverID: UUID) -> Bool
    /// The access token to send, refreshed if needed (single flight per server). nil = not signed in.
    func accessToken(serverID: UUID, forceRefresh: Bool) async throws -> String?
}

/// Fake for tests and `--debug-*` runs.
@MainActor
final class InMemoryMCPAuth: MCPOAuthAuthorizing {
    private(set) var tokens: [UUID: String] = [:]
    var signInError: Error?
    private(set) var signInCalls: [UUID] = []
    private(set) var clients: [UUID: MCPServerConfig.OAuthClient] = [:]

    init() {}

    func signIn(serverID: UUID, url: String, client: MCPServerConfig.OAuthClient?) async throws {
        signInCalls.append(serverID)
        clients[serverID] = client
        if let signInError { throw signInError }
        tokens[serverID] = "token-\(serverID.uuidString)"
    }

    func signOut(serverID: UUID) { tokens[serverID] = nil }
    func isSignedIn(serverID: UUID) -> Bool { tokens[serverID] != nil }
    func accessToken(serverID: UUID, forceRefresh: Bool) async throws -> String? { tokens[serverID] }
}
