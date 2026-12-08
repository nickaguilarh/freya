import SwiftUI

/// Turn the local work database on and, optionally, sync it with Turso (URL in preferences, token in the Keychain).
struct StorageSettingsView: View {
    let settings: AppSettings
    /// Opens the database and syncs it if Turso is configured. Throws with a readable message on failure.
    let checkConnection: () async throws -> Void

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
        case ok
        case failed(String)
    }

    var body: some View {
        Form {
            databaseSection
            tursoSection
            tokenSection
            connectionSection
        }
        .formStyle(.grouped)
        .onAppear { settings.refreshTursoTokenState() }
    }

    // MARK: Database

    private var databaseSection: some View {
        Section("Work database") {
            Toggle("Keep work entries, tasks and cron jobs", isOn: settings.binding(\.features.workStore))
            Text("Stored on this Mac in Application Support. Takes effect the next time Freya starts.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Turso

    private var urlBinding: Binding<String> {
        Binding(get: { settings.preferences.tursoURL ?? "" },
                set: { value in
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    settings.update { $0.tursoURL = trimmed.isEmpty ? nil : trimmed }
                })
    }

    private var tursoSection: some View {
        Section("Turso") {
            TextField("Database URL", text: urlBinding, prompt: Text("libsql://freya.turso.io"))
                .autocorrectionDisabled()
            Text("Leave empty to keep the database only on this Mac.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var tokenSection: some View {
        Section("Auth token") {
            SecureField("Token", text: $tokenDraft,
                        prompt: Text(settings.hasTursoToken ? "Saved. Paste a new token to replace it" : "Turso auth token"))
                .autocorrectionDisabled()

            HStack {
                Button("Save token", action: saveToken)
                    .disabled(tokenDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                if settings.hasTursoToken {
                    Button("Remove token", role: .destructive, action: removeToken)
                }
                Spacer()
                if let tokenMessage {
                    Text(tokenMessage.text)
                        .font(.caption)
                        .foregroundStyle(tokenMessage.isError ? .red : .green)
                }
            }

            Text("Stored in your Keychain, never in the preferences file.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func saveToken() {
        do {
            try settings.saveTursoToken(tokenDraft)
            tokenDraft = ""
            tokenMessage = Message(text: "Saved", isError: false)
        } catch {
            tokenMessage = Message(text: error.localizedDescription, isError: true)
        }
    }

    private func removeToken() {
        do {
            try settings.clearTursoToken()
            tokenMessage = Message(text: "Removed", isError: false)
        } catch {
            tokenMessage = Message(text: error.localizedDescription, isError: true)
        }
    }

    // MARK: Connection

    private var connectionSection: some View {
        Section {
            HStack {
                Button("Test connection") { Task { await runCheck() } }
                    .disabled(status == .checking || !settings.preferences.features.workStore)
                Spacer()
                switch status {
                case .checking:
                    ProgressView().controlSize(.small)
                case .ok:
                    Text("Connected and synced").font(.caption).foregroundStyle(.green)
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
            try await checkConnection()
            status = .ok
        } catch {
            status = .failed(error.localizedDescription)
        }
    }
}
