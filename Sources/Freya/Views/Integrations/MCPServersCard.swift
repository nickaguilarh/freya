import SwiftUI

/// External MCP servers Freya connects to as a client: master switch, the list with status, and an
/// "Add server" sheet with presets, key/value secrets and a Test button.
struct MCPServersCard: View {
    let settings: AppSettings
    let session: MCPClientSession
    let share: SlackShareSession
    let onShareBoardSummary: () async -> Void

    @AppStorage("freya.mcpClientExplained") private var explained = false
    @State private var showExplanation = false
    @State private var showAdd = false

    private var isEnabled: Bool { settings.preferences.features.mcpClient }
    private var servers: [MCPServerConfig] { settings.preferences.mcpServers }

    private var enableToggle: Binding<Bool> {
        Binding(
            get: { isEnabled },
            set: { newValue in
                if newValue && !explained { showExplanation = true } else { settings.update { $0.features.mcpClient = newValue } }
            }
        )
    }

    var body: some View {
        IntegrationCard(symbol: "externaldrive.connected.to.line.below", title: "MCP servers (use other tools)",
                        isEnabled: enableToggle) {
            VStack(alignment: .leading, spacing: 12) {
                if servers.isEmpty {
                    Text("No servers yet.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(servers) { server in row(server) }
                HStack {
                    Button("Add server") { showAdd = true }
                    Spacer()
                }
                if hasSlackServer { slackSection }
                Text("Freya connects to these servers so the assistant and automations can use their tools. "
                     + "Servers that run a command (stdio) start a program on this Mac with your permissions.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .disabled(!isEnabled)
            .opacity(isEnabled ? 1 : 0.5)
        }
        .alert("Run local commands?", isPresented: $showExplanation) {
            Button("Enable") {
                explained = true
                settings.update { $0.features.mcpClient = true }
            }
            .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Servers of type command (stdio) start a program on this Mac, such as npx, with the arguments and "
                 + "environment you enter. Only add servers you trust. Their tools can read or change data in the "
                 + "services you connect.")
        }
        .sheet(isPresented: $showAdd) {
            AddMCPServerSheet(settings: settings, session: session)
        }
    }

    // MARK: Slack

    private var hasSlackServer: Bool {
        servers.contains { server in
            if case .http(let url) = server.transport { return URL(string: url)?.host?.lowercased().hasSuffix("slack.com") == true }
            return false
        }
    }

    /// Where board shares and automations post by default, through the Slack server above.
    private var slackSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().opacity(0.4)
            Text("Slack: default channel").font(.caption).foregroundStyle(.secondary)
            TextField("Channel", text: Binding(
                get: { settings.preferences.slackChannel ?? "" },
                set: { value in
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    settings.update { $0.slackChannel = trimmed.isEmpty ? nil : trimmed }
                }), prompt: Text("#general"))
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
            HStack {
                Button("Send board summary") { Task { await onShareBoardSummary() } }
                    .disabled((settings.preferences.slackChannel ?? "").isEmpty || share.status == .sending)
                Spacer()
            }
        }
    }

    // MARK: Row

    private func row(_ server: MCPServerConfig) -> some View {
        let status = session.status(of: server.id)
        return HStack(spacing: 8) {
            Circle().fill(color(status)).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(server.name).font(.system(size: 12, weight: .semibold))
                Text(detail(status, server: server))
                    .font(.caption2).foregroundStyle(isFailed(status) ? .red : .secondary)
                    .lineLimit(2)
            }
            Spacer()
            signInControl(server, status: status)
            Toggle("Enabled", isOn: Binding(
                get: { server.isEnabled },
                set: { value in
                    settings.update { prefs in
                        if let index = prefs.mcpServers.firstIndex(where: { $0.id == server.id }) {
                            prefs.mcpServers[index].isEnabled = value
                        }
                    }
                }
            ))
            .labelsHidden().toggleStyle(.switch).controlSize(.mini)
            Button(role: .destructive) {
                settings.update { $0.mcpServers.removeAll { $0.id == server.id } }
                session.removeServer(id: server.id)
            } label: { Image(systemName: "trash") }
            .buttonStyle(.borderless)
            .help("Delete server")
        }
    }

    @ViewBuilder
    private func signInControl(_ server: MCPServerConfig, status: MCPClientSession.Status) -> some View {
        if session.supportsSignIn, case .http = server.transport {
            if session.isSignedIn(server.id) {
                Button("Sign out") { session.signOut(server) }.controlSize(.small)
            } else {
                Button("Sign in") { Task { await session.signIn(server) } }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .disabled(status == .connecting)
                    .help("Opens your browser to sign in to this server")
            }
        }
    }

    private func isFailed(_ status: MCPClientSession.Status) -> Bool {
        if case .failed = status { return true }
        return false
    }

    private func color(_ status: MCPClientSession.Status) -> Color {
        switch status {
        case .idle: return .gray
        case .connecting: return .yellow
        case .connected: return .green
        case .failed: return .red
        case .signInRequired: return .orange
        }
    }

    private func detail(_ status: MCPClientSession.Status, server: MCPServerConfig) -> String {
        switch status {
        case .idle: return server.isEnabled ? "Not connected" : "Off"
        case .connecting: return "Connecting..."
        case .connected(let count): return count == 1 ? "1 tool" : "\(count) tools"
        case .failed(let message): return message
        case .signInRequired: return "Sign in required"
        }
    }
}

// MARK: - Add server

private struct AddMCPServerSheet: View {
    let settings: AppSettings
    let session: MCPClientSession
    @Environment(\.dismiss) private var dismiss

    private struct Pair: Identifiable {
        let id = UUID()
        var key = ""
        var value = ""
    }

    private struct Preset: Identifiable {
        let name: String
        let isHTTP: Bool
        let command: String
        let args: String
        let url: String
        let keys: [String]
        var callbackPort = ""
        var id: String { name }
    }

    private static let presets = [
        Preset(name: "Slack", isHTTP: false, command: "npx", args: "-y @modelcontextprotocol/server-slack", url: "",
               keys: ["SLACK_BOT_TOKEN", "SLACK_TEAM_ID"]),
        Preset(name: "Slack (remote, sign in)", isHTTP: true, command: "", args: "", url: "https://mcp.slack.com/mcp",
               keys: [], callbackPort: "8765"),
        Preset(name: "GitHub", isHTTP: false, command: "npx", args: "-y @modelcontextprotocol/server-github", url: "",
               keys: ["GITHUB_PERSONAL_ACCESS_TOKEN"]),
        Preset(name: "GitHub (remote)", isHTTP: true, command: "", args: "", url: "https://api.githubcopilot.com/mcp/",
               keys: ["bearer"]),
        Preset(name: "Filesystem", isHTTP: false, command: "npx", args: "-y @modelcontextprotocol/server-filesystem ~/Documents",
               url: "", keys: [])
    ]

    @State private var draftID = UUID()
    @State private var name = ""
    @State private var isHTTP = false
    @State private var command = ""
    @State private var args = ""
    @State private var url = ""
    @State private var oauthClientID = ""
    @State private var callbackPort = ""
    @State private var clientSecret = ""
    @State private var pairs: [Pair] = [Pair()]
    @State private var testing = false
    @State private var testResult: MCPClientSession.Status?
    @State private var saveError: String?

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && (isHTTP ? !url.trimmingCharacters(in: .whitespaces).isEmpty : !command.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Add MCP server").font(.headline)
                Spacer()
                Menu("Preset") {
                    ForEach(Self.presets) { preset in Button(preset.name) { apply(preset) } }
                }
                .fixedSize()
            }
            TextField("Name", text: $name, prompt: Text("Slack")).textFieldStyle(.roundedBorder)
            Picker("Type", selection: $isHTTP) {
                Text("Command (stdio)").tag(false)
                Text("HTTP").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden()
            if isHTTP {
                TextField("URL", text: $url, prompt: Text("https://example.com/mcp")).textFieldStyle(.roundedBorder)
                oauthFields
            } else {
                TextField("Command", text: $command, prompt: Text("npx")).textFieldStyle(.roundedBorder)
                TextField("Arguments", text: $args, prompt: Text("-y @modelcontextprotocol/server-slack"))
                    .textFieldStyle(.roundedBorder)
            }
            secretsEditor
            if let testResult { testSummary(testResult) }
            if let saveError { Text(saveError).font(.caption).foregroundStyle(.red) }
            HStack {
                Button(testing ? "Testing..." : "Test") { Task { await runTest() } }
                    .disabled(!canSave || testing)
                Spacer()
                Button("Cancel") { cancel() }
                Button("Add", action: save).keyboardShortcut(.defaultAction).disabled(!canSave)
            }
        }
        .padding(18)
        .frame(width: 460)
    }

    /// For servers that sign in with OAuth but do not allow automatic registration, like Slack.
    private var oauthFields: some View {
        DisclosureGroup("Sign-in (OAuth) client") {
            VStack(alignment: .leading, spacing: 8) {
                oauthRow("Client ID", hint: "Slack: Basic Information → Client ID") {
                    TextField("", text: $oauthClientID, prompt: Text("1234567890.1234567890"))
                }
                oauthRow("Client secret", hint: "Slack: Basic Information → Client Secret. Kept in your Keychain.") {
                    SecureField("", text: $clientSecret, prompt: Text("Paste the secret"))
                }
                oauthRow("Callback port", hint: "Register http://localhost:<port>/callback in the app's Redirect URLs.") {
                    TextField("", text: $callbackPort, prompt: Text("8765"))
                }
                Text("Leave all three empty if the server registers Freya by itself. Then press Sign in on the server's row.")
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 4)
        }
        .font(.caption)
    }

    private func oauthRow<Field: View>(_ title: String, hint: String, @ViewBuilder field: () -> Field) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.weight(.semibold))
            field().textFieldStyle(.roundedBorder).labelsHidden()
            Text(hint).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var secretsEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(isHTTP ? "Headers (use bearer for a token)" : "Environment variables")
                .font(.caption).foregroundStyle(.secondary)
            ForEach($pairs) { $pair in
                HStack {
                    TextField("Name", text: $pair.key).textFieldStyle(.roundedBorder)
                    SecureField("Value", text: $pair.value).textFieldStyle(.roundedBorder)
                    Button { pairs.removeAll { $0.id == pair.id }; if pairs.isEmpty { pairs = [Pair()] } } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                }
            }
            Button { pairs.append(Pair()) } label: { Label("Add variable", systemImage: "plus") }
                .buttonStyle(.borderless).font(.caption)
            Text("Stored in your Keychain, never in the preferences file.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func testSummary(_ status: MCPClientSession.Status) -> some View {
        switch status {
        case .connected(let count):
            VStack(alignment: .leading, spacing: 2) {
                Label("Connected: \(count) tools", systemImage: "checkmark.seal.fill").font(.caption).foregroundStyle(.green)
                Text(session.lastTestTools.prefix(12).joined(separator: ", ") + (count > 12 ? ", ..." : ""))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(3)
            }
        case .failed(let message):
            Text(message).font(.caption).foregroundStyle(.red).lineLimit(4)
        case .signInRequired:
            Text("This server needs a sign-in. Add it, then press Sign in on its row.")
                .font(.caption).foregroundStyle(.orange)
        default:
            EmptyView()
        }
    }

    // MARK: Actions

    private func apply(_ preset: Preset) {
        name = preset.name
        isHTTP = preset.isHTTP
        command = preset.command
        args = preset.args
        url = preset.url
        callbackPort = preset.callbackPort
        pairs = preset.keys.isEmpty ? [Pair()] : preset.keys.map { Pair(key: $0) }
        testResult = nil
    }

    private var secretDictionary: [String: String] {
        var result: [String: String] = [:]
        for pair in pairs {
            let key = pair.key.trimmingCharacters(in: .whitespaces)
            if !key.isEmpty, !pair.value.isEmpty { result[key] = pair.value }
        }
        return result
    }

    private func makeConfig() -> MCPServerConfig {
        let transport: MCPServerConfig.Transport = isHTTP
            ? .http(url: url.trimmingCharacters(in: .whitespacesAndNewlines))
            : .stdio(command: command.trimmingCharacters(in: .whitespaces), args: Self.splitArguments(args).map(Self.expandHome))
        let clientID = oauthClientID.trimmingCharacters(in: .whitespaces)
        let oauth = isHTTP && !clientID.isEmpty
            ? MCPServerConfig.OAuthClient(clientID: clientID, callbackPort: Int(callbackPort.trimmingCharacters(in: .whitespaces)))
            : nil
        return MCPServerConfig(id: draftID, name: name.trimmingCharacters(in: .whitespaces), transport: transport, oauth: oauth)
    }

    private func runTest() async {
        testing = true
        defer { testing = false }
        do {
            try session.setSecrets(secretDictionary, for: draftID)
            try session.setOAuthClientSecret(clientSecret, for: draftID)
            testResult = await session.test(makeConfig())
        } catch {
            testResult = .failed(error.localizedDescription)
        }
    }

    private func save() {
        do {
            try session.setSecrets(secretDictionary, for: draftID)
            try session.setOAuthClientSecret(clientSecret, for: draftID)
        } catch {
            saveError = error.localizedDescription
            return
        }
        let config = makeConfig()
        settings.update { $0.mcpServers.append(config) }
        dismiss()
    }

    private func cancel() {
        session.removeServer(id: draftID) // drops the secrets saved for a Test
        dismiss()
    }

    private static func expandHome(_ argument: String) -> String {
        argument.hasPrefix("~/") ? (argument as NSString).expandingTildeInPath : argument
    }

    /// Splits on spaces; single or double quotes group words with spaces.
    static func splitArguments(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quote: Character?
        var hasToken = false
        for char in text {
            if let open = quote {
                if char == open { quote = nil } else { current.append(char) }
            } else if char == "\"" || char == "'" {
                quote = char
                hasToken = true
            } else if char == " " || char == "\t" || char == "\n" {
                if hasToken || !current.isEmpty { result.append(current) }
                current = ""
                hasToken = false
            } else {
                current.append(char)
            }
        }
        if hasToken || !current.isEmpty { result.append(current) }
        return result
    }
}
