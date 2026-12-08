import Foundation

/// Errors shown to the user, in plain words.
enum SlackError: LocalizedError, Equatable {
    case missingToken
    case emptyChannel
    case api(code: String)
    case rateLimited(retryAfter: Int?)
    case http(status: Int)
    case network(String)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .missingToken:
            "No Slack token yet. Add the bot token in Integrations."
        case .emptyChannel:
            "No Slack channel yet. Set one in Integrations, for example #general."
        case .api(let code):
            Self.describe(code)
        case .rateLimited(let retryAfter):
            retryAfter.map { "Slack is rate limiting requests. Try again in \($0) s." }
                ?? "Slack is rate limiting requests. Try again in a moment."
        case .http(let status):
            "Slack request failed (\(status))."
        case .network(let message):
            "Network problem: \(message)"
        case .badResponse:
            "Unexpected response from Slack."
        }
    }

    private static func describe(_ code: String) -> String {
        switch code {
        case "not_authed", "invalid_auth", "token_revoked", "token_expired", "account_inactive":
            "Invalid Slack token."
        case "channel_not_found", "not_in_channel", "is_archived":
            "Channel not found or the bot is not in it: invite it with /invite."
        case "missing_scope":
            "The Slack token is missing the chat:write scope."
        case "no_text", "msg_too_long":
            "Slack rejected the message (\(code))."
        default:
            "Slack error: \(code)."
        }
    }
}

/// The Slack Web API wire format: building requests and parsing responses.
/// Pure (Foundation only) so it can be tested without a network.
enum SlackWire {
    static let baseURL = "https://slack.com/api/"

    // MARK: Requests

    /// `POST auth.test`: validates the token and says whose it is.
    static func makeAuthTestRequest(token: String?) throws -> URLRequest {
        var request = try makeRequest(method: "auth.test", token: token)
        request.httpBody = Data("{}".utf8)
        return request
    }

    /// `POST chat.postMessage` with Slack mrkdwn. `channel` is a name (`#general`) or an id.
    static func makePostMessageRequest(token: String?, channel: String, text: String) throws -> URLRequest {
        let channel = channel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !channel.isEmpty else { throw SlackError.emptyChannel }
        var request = try makeRequest(method: "chat.postMessage", token: token)
        let body: [String: Any] = ["channel": channel, "text": text, "mrkdwn": true]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private static func makeRequest(method: String, token: String?) throws -> URLRequest {
        let token = token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !token.isEmpty else { throw SlackError.missingToken }
        guard let url = URL(string: baseURL + method) else { throw SlackError.badResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    // MARK: Responses

    /// Maps the HTTP status and Slack's `{"ok":false,"error":"…"}` into an error, or returns when ok.
    /// `retryAfter` is the raw `Retry-After` header, used for 429.
    static func validate(status: Int, retryAfter: String? = nil, body: Data) throws {
        if status == 429 {
            throw SlackError.rateLimited(retryAfter: retryAfter.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) })
        }
        guard (200..<300).contains(status) else { throw SlackError.http(status: status) }
        let envelope = try decodeEnvelope(body)
        if envelope.ok { return }
        if envelope.error == "ratelimited" {
            throw SlackError.rateLimited(retryAfter: retryAfter.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) })
        }
        throw SlackError.api(code: envelope.error ?? "unknown_error")
    }

    /// `{"ok":true,"team":"…","user":"…"}`
    static func parseAuthTest(_ data: Data) throws -> SlackWorkspace {
        let envelope = try decodeEnvelope(data)
        guard envelope.ok else { throw SlackError.api(code: envelope.error ?? "unknown_error") }
        guard let team = envelope.team, let user = envelope.user else { throw SlackError.badResponse }
        return SlackWorkspace(team: team, user: user)
    }

    private struct Envelope: Decodable {
        let ok: Bool
        let error: String?
        let team: String?
        let user: String?
    }

    private static func decodeEnvelope(_ data: Data) throws -> Envelope {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else {
            throw SlackError.badResponse
        }
        return envelope
    }
}
