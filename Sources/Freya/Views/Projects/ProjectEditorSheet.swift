import SwiftUI
import AppKit

/// Creates or edits a project: name, repositories, Slack channel, board and notes.
struct ProjectEditorSheet: View {
    let initial: Project
    let isNew: Bool
    let session: ProjectSession
    let board: BoardSession
    @Environment(\.dismiss) private var dismiss

    @State private var item: Project
    @State private var channel: String
    @State private var newPath = ""
    @State private var confirmDiscard = false

    init(initial: Project, isNew: Bool, session: ProjectSession, board: BoardSession) {
        self.initial = initial
        self.isNew = isNew
        self.session = session
        self.board = board
        _item = State(initialValue: initial)
        _channel = State(initialValue: initial.slackChannel ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(isNew ? "New project" : "Edit project").font(.title3.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22).padding(.vertical, 14)
                .background(Theme.panel)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    TextField("Project name", text: $item.name)
                        .textFieldStyle(.roundedBorder).controlSize(.large)
                        .accessibilityLabel("Project name")
                    parentSection.cardStyle()
                    reposSection.cardStyle()
                    VStack(alignment: .leading, spacing: 8) {
                        sectionTitle("Slack channel")
                        TextField("#channel or id (empty uses the default)", text: $channel)
                            .textFieldStyle(.roundedBorder).accessibilityLabel("Slack channel")
                        inheritHint
                    }
                    .cardStyle()
                    VStack(alignment: .leading, spacing: 6) {
                        sectionTitle("Board")
                        Picker("Board", selection: $item.boardID) {
                            Text("None").tag(UUID?.none)
                            ForEach(board.boards) { Text(board.path(of: $0.id)).tag(UUID?.some($0.id)) }
                        }
                        .labelsHidden().accessibilityLabel("Board")
                        inheritHint
                    }
                    .cardStyle()
                    VStack(alignment: .leading, spacing: 6) {
                        sectionTitle("Notes")
                        TextEditor(text: $item.notes)
                            .font(.system(size: 12)).frame(height: 90)
                            .scrollContentBackground(.hidden).padding(6)
                            .background(Theme.field, in: RoundedRectangle(cornerRadius: 8))
                            .accessibilityLabel("Notes")
                    }
                    .cardStyle()
                }
                .padding(.horizontal, 22).padding(.vertical, 18)
            }
            Divider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { requestClose() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction).disabled(!canSave)
            }
            .padding(14)
            .background(Theme.panel)
        }
        .frame(width: 500, height: 600)
        .background(Theme.window)
        .discardChangesConfirmation(isPresented: $confirmDiscard) { dismiss() }
    }

    private var isModified: Bool {
        item != initial || channel != (initial.slackChannel ?? "") || !newPath.isEmpty
    }

    private func requestClose() {
        if isModified { confirmDiscard = true } else { dismiss() }
    }

    private var parentSection: some View {
        let excluded = session.descendantIDs(of: item.id).union([item.id])
        return VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Parent project")
            Picker("Parent project", selection: $item.parentID) {
                Text("None").tag(UUID?.none)
                ForEach(session.tree.filter { !excluded.contains($0.project.id) }, id: \.project.id) { entry in
                    Text(session.path(of: entry.project.id)).tag(UUID?.some(entry.project.id))
                }
            }
            .labelsHidden().accessibilityLabel("Parent project")
        }
    }

    @ViewBuilder private var inheritHint: some View {
        if item.parentID != nil {
            Text("Empty fields use the parent's.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var reposSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Repositories")
            ForEach(item.repoPaths, id: \.self) { path in
                let status = RepoPathStatus.check(path)
                HStack(spacing: 8) {
                    Image(systemName: status.symbol).foregroundStyle(status.color).accessibilityLabel(status.label)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(path).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                        Text(status.label).font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { item.repoPaths.removeAll { $0 == path } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).accessibilityLabel("Remove \(path)")
                }
            }
            HStack {
                TextField("Paste a path", text: $newPath).textFieldStyle(.roundedBorder).onSubmit(addTyped)
                    .accessibilityLabel("Repository path")
                Button("Add", action: addTyped).disabled(newPath.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Choose…", action: choose)
            }
            inheritHint
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).textCase(.uppercase)
    }

    private var canSave: Bool { !item.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func addTyped() {
        add((newPath.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath)
        newPath = ""
    }

    private func add(_ path: String) {
        guard !path.isEmpty, !item.repoPaths.contains(path) else { return }
        item.repoPaths.append(path)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach { add($0.path) }
    }

    private func save() {
        var result = item
        result.name = result.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = channel.trimmingCharacters(in: .whitespaces)
        result.slackChannel = trimmed.isEmpty ? nil : trimmed
        Task { if isNew { await session.add(result) } else { await session.update(result) } }
        dismiss()
    }
}

/// Whether a repository path exists and is a git repository (a `.git` directory or file for worktrees).
private enum RepoPathStatus {
    case missing, notRepo, repo

    static func check(_ path: String) -> RepoPathStatus {
        var isDirectory: ObjCBool = false
        let manager = FileManager.default
        guard manager.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .missing
        }
        let git = (path as NSString).appendingPathComponent(".git")
        return manager.fileExists(atPath: git) ? .repo : .notRepo
    }

    var label: String {
        switch self {
        case .missing: "Folder not found"
        case .notRepo: "Not a git repository"
        case .repo: "Git repository"
        }
    }

    var symbol: String {
        switch self {
        case .missing: "xmark.circle.fill"
        case .notRepo: "exclamationmark.triangle.fill"
        case .repo: "checkmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .missing: .red
        case .notRepo: .orange
        case .repo: .green
        }
    }
}
