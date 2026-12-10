import SwiftUI

/// The Projects section: per-project configuration (repositories, Slack channel, linked board) that
/// automations and AI tools use as context.
struct ProjectsView: View {
    let session: ProjectSession
    let board: BoardSession

    @State private var editing: Project?
    @State private var pendingDelete: Project?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Projects").font(.title2.weight(.semibold))
                Spacer()
                Button { editing = session.draft(name: "") } label: { Label("New project", systemImage: "plus") }
                    .keyboardShortcut("n")
                    .help("New project (⌘N)")
                    .accessibilityLabel("New project")
            }
            .padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 14)
            Divider().opacity(0.4)
            if let message = session.errorMessage {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange).padding(.horizontal, 24).padding(.top, 10)
            }
            if !session.isLoaded {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if session.projects.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "folder").font(.system(size: 34)).foregroundStyle(.secondary)
                    Text("No projects yet").font(.headline)
                    Text("Links repositories, a Slack channel and a board, so automations know where to look.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 360)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(session.tree, id: \.project.id) { entry in row(entry.project, depth: entry.depth) }
                    }
                    .padding(24)
                }
            }
        }
        .sheet(item: $editing) { project in
            ProjectEditorSheet(initial: project, isNew: session.project(id: project.id) == nil,
                               session: session, board: board)
        }
        .confirmationDialog("Delete project", isPresented: deleteBinding, titleVisibility: .visible,
                            presenting: pendingDelete) { item in
            Button("Delete \"\(item.name)\"", role: .destructive) { Task { await session.delete(id: item.id) } }
                .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text(deleteMessage(item))
        }
    }

    private var deleteBinding: Binding<Bool> {
        Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })
    }

    private func deleteMessage(_ item: Project) -> String {
        let base = "Only the project's settings are removed, not the repositories or the board."
        let hasChildren = session.projects.contains { $0.parentID == item.id }
        return hasChildren ? base + " Its sub-projects move up one level." : base
    }

    private func row(_ project: Project, depth: Int) -> some View {
        HStack(alignment: .top, spacing: 12) {
            if depth > 0 {
                Image(systemName: "arrow.turn.down.right").font(.caption).foregroundStyle(.tertiary)
                    .padding(.top, 4).accessibilityHidden(true)
            }
            Image(systemName: "folder.fill").foregroundStyle(.secondary).padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(project.name).font(.system(size: 14, weight: .semibold))
                Text(details(project)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button { editing = subProjectDraft(of: project) } label: { Image(systemName: "folder.badge.plus") }
                .buttonStyle(.borderless).help("Add sub-project").accessibilityLabel("Add sub-project to \(project.name)")
            Button { editing = project } label: { Image(systemName: "pencil") }
                .buttonStyle(.borderless).help("Edit").accessibilityLabel("Edit \(project.name)")
            Button { pendingDelete = project } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless).help("Delete").accessibilityLabel("Delete \(project.name)")
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { editing = project }
        .padding(.leading, CGFloat(depth) * 22)
    }

    private func subProjectDraft(of project: Project) -> Project {
        var draft = session.draft(name: "")
        draft.parentID = project.id
        return draft
    }

    private func details(_ project: Project) -> String {
        let own = project
        let merged = session.effective(project)
        let repoText = "\(merged.repoPaths.count) \(merged.repoPaths.count == 1 ? "repo" : "repos")"
        var parts = [own.repoPaths.isEmpty && !merged.repoPaths.isEmpty ? repoText + " (inherited)" : repoText]
        if let channel = merged.slackChannel, !channel.isEmpty {
            parts.append(isEmpty(own.slackChannel) ? channel + " (inherited)" : channel)
        }
        if let id = merged.boardID, board.boards.contains(where: { $0.id == id }) {
            parts.append(own.boardID == nil ? board.path(of: id) + " (inherited)" : board.path(of: id))
        }
        return parts.joined(separator: "  ·  ")
    }

    private func isEmpty(_ text: String?) -> Bool { text?.isEmpty ?? true }
}
