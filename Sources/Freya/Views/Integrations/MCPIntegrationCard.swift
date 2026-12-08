import AppKit
import SwiftUI

/// AI tools: lets the in-app assistant use the tool groups (board, ...) and, if the user opts in,
/// exposes them as an MCP server on this Mac for other apps. General on purpose: new tool groups show up here.
struct MCPIntegrationCard: View {
    let settings: AppSettings
    let status: ExternalAccessStatus

    @State private var copied: String?
    @State private var portDraft = ""

    private var config: AIToolsConfig { settings.preferences.aiTools }
    private var url: String { "http://127.0.0.1:\(config.port)/mcp" }

    var body: some View {
        IntegrationCard(symbol: "wrench.and.screwdriver", title: "AI tools (MCP)") {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("Let Freya's assistant use these tools", isOn: settings.binding(\.aiTools.assistantEnabled))
                groupsRow
                Divider().opacity(0.4)
                Toggle("Allow other apps (external MCP)", isOn: settings.binding(\.aiTools.externalEnabled))
                if config.externalEnabled { externalRow }
                Text("Off by default. When on, Freya listens only on this Mac (127.0.0.1) and every request needs the token.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear {
            settings.refreshMCPTokenState()
            portDraft = String(config.port)
        }
    }

    @ViewBuilder
    private var groupsRow: some View {
        if !status.groups.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Tools").font(.caption).foregroundStyle(.secondary)
                ForEach(status.groups, id: \.id) { group in
                    Toggle(group.title, isOn: groupBinding(group.id))
                        .controlSize(.small)
                }
            }
        }
    }

    private func groupBinding(_ id: String) -> Binding<Bool> {
        Binding(get: { !config.disabledProviders.contains(id) },
                set: { on in
                    settings.update {
                        $0.aiTools.disabledProviders.removeAll { $0 == id }
                        if !on { $0.aiTools.disabledProviders.append(id) }
                    }
                })
    }

    private var externalRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            stateLabel
            HStack {
                Text("Port").font(.caption).foregroundStyle(.secondary)
                TextField("Port", text: $portDraft)
                    .textFieldStyle(.roundedBorder).frame(width: 80)
                    .onSubmit(applyPort)
                Button("Apply", action: applyPort)
                    .disabled(Int(portDraft) == config.port)
            }
            HStack {
                Button(settings.hasMCPToken ? "Generate new token" : "Generate token", action: rotate)
                Button("Copy token") { copy(settings.mcpToken(), label: "Token") }
                    .disabled(!settings.hasMCPToken)
                Button("Copy command for Claude Code") { copy(command, label: "Command") }
                    .disabled(!settings.hasMCPToken)
            }
            if let copied {
                Text("\(copied) copied").font(.caption).foregroundStyle(.green)
            }
            Text("Endpoint: \(url)\nSend the header Authorization: Bearer <token>. A new token stops the old one working.")
                .font(.caption2).foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private var stateLabel: some View {
        switch status.state {
        case .running(let port):
            Label("Listening on 127.0.0.1:\(port)", systemImage: "circle.fill")
                .font(.caption).foregroundStyle(.green)
        case .stopped:
            Label(settings.hasMCPToken ? "Stopped" : "Generate a token to start the server", systemImage: "circle")
                .font(.caption).foregroundStyle(.secondary)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.red).lineLimit(2)
        }
    }

    private var command: String {
        "claude mcp add --transport http freya \(url) --header \"Authorization: Bearer \(settings.mcpToken() ?? "")\""
    }

    private func applyPort() {
        guard let port = Int(portDraft), AIToolsConfig.portRange.contains(port) else {
            portDraft = String(config.port)
            return
        }
        settings.update { $0.aiTools.port = port }
    }

    private func rotate() {
        _ = try? settings.rotateMCPToken()
    }

    private func copy(_ text: String?, label: String) {
        guard let text else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = label
    }
}
