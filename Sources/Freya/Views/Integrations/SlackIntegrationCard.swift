import SwiftUI

/// Slack: enable, bot token (Keychain), channel, connection test and a board summary share.
struct SlackIntegrationCard: View {
    let settings: AppSettings
    let share: SlackShareSession
    let checkConnection: () async throws -> SlackWorkspace
    let onShareBoardSummary: () async -> Void

    @State private var tokenDraft = ""
    @State private var tokenMessage: Message?
    @State private var status = Status.idle

    private struct Message {
        let text: String
        let isError: Bool
    }

    private enum Status: Equatable {
        case idle
        case checking
        case ok(String)
        case failed(String)
    }

    private var isEnabled: Bool { settings.preferences.features.slack }
    private var channel: String {
        settings.preferences.slackChannel?.trimmingCharacters(in: .whitespaces) ?? ""
    }
    private var canShare: Bool { isEnabled && settings.hasSlackToken && !channel.isEmpty && share.status != .sending }

    var body: some View {
        IntegrationCard(symbol: "number", title: "Slack", isEnabled: settings.binding(\.features.slack)) {
            VStack(alignment: .leading, spacing: 12) {
                tokenRow
                channelRow
                Divider().opacity(0.4)
                actionsRow
                Text("Create a Slack app with the bot scope chat:write and install it to your workspace. "
                     + "Paste the Bot User OAuth token here, then invite the bot to the channel with /invite @bot.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .disabled(!isEnabled)
            .opacity(isEnabled ? 1 : 0.5)
        }
        .onAppear { settings.refreshSlackTokenState() }
    }

    // MARK: Token

    private var tokenRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Bot token").font(.caption).foregroundStyle(.secondary)
            SecureField("Token", text: $tokenDraft,
                        prompt: Text(settings.hasSlackToken ? "Token saved. Paste a new one to replace it" : "xoxb-..."))
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
            HStack {
                Button("Save", action: saveToken)
                    .disabled(tokenDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                if settings.hasSlackToken {
                    Button("Clear", role: .destructive, action: clearToken)
                    Label("Token saved", systemImage: "checkmark.seal.fill")
                        .font(.caption).foregroundStyle(.green)
                }
                Spacer()
                if let tokenMessage {
                    Text(tokenMessage.text)
                        .font(.caption)
                        .foregroundStyle(tokenMessage.isError ? .red : .green)
                        .lineLimit(2)
                }
            }
            Text("Stored in your Keychain, never in the preferences file.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func saveToken() {
        do {
            try settings.saveSlackToken(tokenDraft)
            tokenDraft = ""
            tokenMessage = Message(text: "Saved", isError: false)
        } catch {
            tokenMessage = Message(text: error.localizedDescription, isError: true)
        }
    }

    private func clearToken() {
        do {
            try settings.clearSlackToken()
            tokenMessage = Message(text: "Removed", isError: false)
        } catch {
            tokenMessage = Message(text: error.localizedDescription, isError: true)
        }
    }

    // MARK: Channel

    private var channelBinding: Binding<String> {
        Binding(get: { settings.preferences.slackChannel ?? "" },
                set: { value in
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    settings.update { $0.slackChannel = trimmed.isEmpty ? nil : trimmed }
                })
    }

    private var channelRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Channel").font(.caption).foregroundStyle(.secondary)
            TextField("Channel", text: channelBinding, prompt: Text("#general"))
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
        }
    }

    // MARK: Actions

    private var actionsRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("Test connection") { Task { await runCheck() } }
                    .disabled(status == .checking || !settings.hasSlackToken)
                Spacer()
                switch status {
                case .checking:
                    ProgressView().controlSize(.small)
                case .ok(let text):
                    Text(text).font(.caption).foregroundStyle(.green).lineLimit(2)
                case .failed(let message):
                    Text(message).font(.caption).foregroundStyle(.red).lineLimit(2)
                case .idle:
                    EmptyView()
                }
            }
            HStack {
                Button("Send board summary") { Task { await onShareBoardSummary() } }
                    .disabled(!canShare)
                Spacer()
                switch share.status {
                case .sending:
                    ProgressView().controlSize(.small)
                case .sent(let text):
                    Text(text).font(.caption).foregroundStyle(.green).lineLimit(2)
                case .failed(let message):
                    Text(message).font(.caption).foregroundStyle(.red).lineLimit(2)
                case .idle:
                    EmptyView()
                }
            }
        }
    }

    private func runCheck() async {
        status = .checking
        do {
            let workspace = try await checkConnection()
            status = .ok("Connected to \(workspace.team) as \(workspace.user)")
        } catch {
            status = .failed(error.localizedDescription)
        }
    }
}
