import Foundation

/// An external MCP server Freya connects to as a client. Secrets (env values, bearer tokens) are NOT here:
/// they live in the Keychain, keyed by `id`.
struct MCPServerConfig: Codable, Equatable, Identifiable, Sendable {
    enum Transport: Codable, Equatable, Sendable {
        /// Spawns `command` with `args` and talks JSON-RPC over its stdin/stdout.
        case stdio(command: String, args: [String])
        /// Streamable HTTP endpoint (JSON responses).
        case http(url: String)
    }

    /// A pre-registered OAuth client, for servers that do not allow automatic registration (Slack).
    /// Not a secret: it is a public client that signs in with PKCE.
    struct OAuthClient: Codable, Equatable, Sendable {
        var clientID: String
        /// Fixed port of the loopback redirect (`http://localhost:<port>/callback`), as registered with the server.
        /// nil = a free port, which only works with automatic registration.
        var callbackPort: Int?

        init(clientID: String, callbackPort: Int? = nil) {
            self.clientID = clientID
            self.callbackPort = callbackPort
        }
    }

    var id: UUID
    var name: String
    var transport: Transport
    /// Optional, so servers saved before this field existed still decode.
    var oauth: OAuthClient?
    var isEnabled: Bool

    init(id: UUID = UUID(), name: String, transport: Transport, oauth: OAuthClient? = nil, isEnabled: Bool = true) {
        self.oauth = oauth
        self.id = id
        self.name = name
        self.transport = transport
        self.isEnabled = isEnabled
    }

    /// `slack`-style prefix for tool names: lowercase letters, digits and underscores.
    var toolPrefix: String {
        let mapped = name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "_" }
        let slug = String(mapped).split(separator: "_", omittingEmptySubsequences: true).joined(separator: "_")
        return slug.isEmpty ? "server" : slug
    }
}

/// Due-date reminders for board cards.
struct RemindersConfig: Codable, Equatable {
    var enabled = true
    /// Time of day the reminders fire.
    var hour = 9
    var minute = 0
    /// Also remind the day before the due date.
    var remindDayBefore = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        hour = min(max((try? c.decodeIfPresent(Int.self, forKey: .hour)) ?? 9, 0), 23)
        minute = min(max((try? c.decodeIfPresent(Int.self, forKey: .minute)) ?? 0, 0), 59)
        remindDayBefore = (try? c.decodeIfPresent(Bool.self, forKey: .remindDayBefore)) ?? false
    }
}
