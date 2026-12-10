import SwiftUI

/// The Automations section: every automation with its schedule, next run and last result, and the
/// controls to enable, run, edit and delete it. An empty state offers the templates.
struct AutomationsView: View {
    let session: AutomationSession
    let projects: ProjectSession
    let board: BoardSession
    /// Opens the chat with a run as context, for follow-up questions.
    let onContinueInChat: (AutomationRunTrace) -> Void

    @State private var editing: Automation?
    @State private var inspecting: AutomationRunTrace?
    @State private var pendingDelete: Automation?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().opacity(0.4)
            if let message = session.errorMessage {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange).padding(.horizontal, 24).padding(.top, 10)
            }
            if !session.isLoaded {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if session.automations.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(session.automations) { automation in
                            AutomationRow(automation: automation,
                                          session: session,
                                          projectName: automation.projectID.flatMap { projects.project(id: $0).map { projects.path(of: $0.id) } },
                                          onDetails: { inspecting = session.trace(for: automation.id) },
                                          onEdit: { editing = automation },
                                          onDelete: { pendingDelete = automation })
                        }
                    }
                    .padding(24)
                }
            }
        }
        .sheet(item: $editing) { automation in
            AutomationEditorSheet(initial: automation, isNew: !session.automations.contains { $0.id == automation.id },
                                  session: session, projects: projects, board: board)
        }
        .sheet(item: Binding(get: { inspecting.map(TraceItem.init) }, set: { if $0 == nil { inspecting = nil } })) { item in
            AutomationRunDetailsSheet(trace: item.trace, onContinueInChat: onContinueInChat)
        }
        .confirmationDialog("Delete automation", isPresented: deleteBinding, titleVisibility: .visible,
                            presenting: pendingDelete) { item in
            Button("Delete \"\(item.title)\"", role: .destructive) { Task { await session.delete(id: item.id) } }
                .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It will stop running. This can't be undone.")
        }
    }

    private var deleteBinding: Binding<Bool> {
        Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })
    }

    private var header: some View {
        HStack {
            Text("Automations").font(.title2.weight(.semibold))
            Spacer()
            Menu {
                ForEach(AutomationTemplate.allCases) { template in
                    Button(template.title) { create(template) }
                }
                Divider()
                Button("Blank automation") { editing = session.draft(title: "") }
            } label: {
                Label("New automation", systemImage: "plus")
            }
            .menuStyle(.borderedButton)
            .fixedSize()
            .hiddenShortcut("n") { editing = session.draft(title: "") }
            .help("New automation (⌘N)")
            .accessibilityLabel("New automation")
        }
        .padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 14)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "bolt.badge.clock").font(.system(size: 34)).foregroundStyle(.secondary)
            Text("No automations yet").font(.headline)
            Text("Run a prompt, a reminder or a tool on a schedule, or on demand. Start from a template:")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack(spacing: 10) {
                ForEach(AutomationTemplate.allCases) { template in
                    Button { create(template) } label: {
                        VStack(spacing: 6) {
                            Image(systemName: template.symbol).font(.system(size: 18))
                            Text(template.title).font(.system(size: 12, weight: .medium))
                            Text(template.blurb).font(.system(size: 10)).foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .padding(10)
                        .frame(width: 150, height: 120, alignment: .top)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(template.title). \(template.blurb)")
                }
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func create(_ template: AutomationTemplate) {
        editing = template.build(from: session.draft(title: template.title))
    }
}

/// Identifiable wrapper so a trace can drive a sheet.
private struct TraceItem: Identifiable {
    let trace: AutomationRunTrace
    var id: Date { trace.startedAt }
}

private struct AutomationRow: View {
    let automation: Automation
    let session: AutomationSession
    let projectName: String?
    let onDetails: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    private var isRunning: Bool { session.runningIDs.contains(automation.id) }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Circle().fill(statusColor).frame(width: 9, height: 9).padding(.top, 6)
                .accessibilityLabel(statusText)
            VStack(alignment: .leading, spacing: 4) {
                Text(automation.title).font(.system(size: 14, weight: .semibold))
                Text(details).font(.caption).foregroundStyle(.secondary)
                if let preview = resultPreview {
                    Text(preview.text).font(.caption).foregroundStyle(preview.isError ? Color.red : Color.secondary)
                        .lineLimit(2).textSelection(.enabled)
                }
            }
            Spacer(minLength: 8)
            controls
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: onEdit)
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Toggle("Enabled", isOn: enabledBinding)
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                .accessibilityLabel("Enable \(automation.title)")
            Button {
                Task { await session.runNow(id: automation.id) }
            } label: {
                if isRunning {
                    ProgressView().controlSize(.small).frame(width: 14, height: 14)
                } else {
                    Image(systemName: "play.fill")
                }
            }
            .buttonStyle(.borderless).disabled(isRunning)
            .help("Run now").accessibilityLabel(isRunning ? "Running" : "Run \(automation.title) now")
            if session.trace(for: automation.id) != nil {
                Button(action: onDetails) { Image(systemName: "list.bullet.rectangle") }
                    .buttonStyle(.borderless).help("Last run: instructions, tools and results")
                    .accessibilityLabel("Details of the last run of \(automation.title)")
            }
            Button(action: onEdit) { Image(systemName: "pencil") }
                .buttonStyle(.borderless).help("Edit").accessibilityLabel("Edit \(automation.title)")
            Button(action: onDelete) { Image(systemName: "trash") }
                .buttonStyle(.borderless).help("Delete").accessibilityLabel("Delete \(automation.title)")
        }
    }

    private var enabledBinding: Binding<Bool> {
        Binding(get: { automation.isEnabled },
                set: { value in Task { await session.setEnabled(id: automation.id, value) } })
    }

    private var details: String {
        var parts = [AutomationScheduleDescription.describe(automation.schedule)]
        if automation.isEnabled, let next = session.nextFire(of: automation) {
            parts.append("next \(next.formatted(date: .abbreviated, time: .shortened))")
        }
        if let projectName { parts.append(projectName) }
        if let name = automation.shortcutName, !name.isEmpty { parts.append("shortcut_\(name)") }
        return parts.joined(separator: "  ·  ")
    }

    private var resultPreview: (text: String, isError: Bool)? {
        if let error = automation.lastError, !error.isEmpty { return (error, true) }
        if let result = automation.lastResult, !result.isEmpty { return (result, false) }
        return nil
    }

    private var statusColor: Color {
        if isRunning { return .blue }
        if automation.lastError?.isEmpty == false { return .red }
        if !automation.isEnabled { return .gray }
        return automation.lastRunAt == nil ? .secondary : .green
    }

    private var statusText: String {
        if isRunning { return "Running" }
        if automation.lastError?.isEmpty == false { return "Last run failed" }
        if !automation.isEnabled { return "Disabled" }
        return automation.lastRunAt == nil ? "Never run" : "Last run succeeded"
    }
}
