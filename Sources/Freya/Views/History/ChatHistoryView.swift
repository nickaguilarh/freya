import SwiftUI

/// The chat history screen: conversations on the left, a read-only transcript on the right.
struct ChatHistoryView: View {
    let history: ChatHistorySession
    let onOpenInNotch: () -> Void

    @State private var selection: UUID?
    @State private var search = ""
    @State private var preview: [ChatMessage] = []
    @State private var isLoadingPreview = false
    @State private var renameTarget: UUID?
    @State private var renameText = ""
    @State private var deleteTarget: UUID?

    private enum Style {
        static let listWidth: CGFloat = 280
    }

    var body: some View {
        VStack(spacing: 0) {
            if let message = history.errorMessage { errorBanner(message) }
            HStack(spacing: 0) {
                sidebar.frame(width: Style.listWidth)
                Divider()
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .toolbar { toolbar }
        .task { await history.reload() }
        .task(id: selection) { await loadPreview() }
        .onChange(of: history.conversations) { _, items in
            // Drop a selection whose conversation no longer exists.
            if let selection, !items.contains(where: { $0.id == selection }) { self.selection = nil }
        }
        .alert("Rename conversation", isPresented: renameBinding) {
            TextField("Title", text: $renameText)
            Button("Rename") { commitRename() }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete this conversation?", isPresented: deleteBinding, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { commitDelete() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The conversation and its messages are removed. This can't be undone.")
        }
    }

    // MARK: - Derived

    private var filtered: [ConversationRecord] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return history.conversations }
        return history.conversations.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }

    private var selected: ConversationRecord? {
        history.conversations.first { $0.id == selection }
    }

    private var renameBinding: Binding<Bool> {
        Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })
    }

    private var deleteBinding: Binding<Bool> {
        Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } })
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Button {
                history.startNew()
                onOpenInNotch()
            } label: {
                Label("New chat", systemImage: "square.and.pencil")
            }
            .help("Start a new chat in the notch")

            Button {
                guard let id = selection else { return }
                Task {
                    await history.open(id: id)
                    onOpenInNotch()
                }
            } label: {
                Label("Continue in notch", systemImage: "arrow.up.forward.app")
            }
            .disabled(selection == nil)
            .help("Continue this conversation in the notch")

            Button {
                guard let selected else { return }
                renameText = selected.title
                renameTarget = selected.id
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            .disabled(selection == nil)
            .help("Rename the conversation")

            Button {
                deleteTarget = selection
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .disabled(selection == nil)
            .help("Delete the conversation")
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            searchField
            if history.conversations.isEmpty {
                placeholder("No conversations yet", detail: "Chats you have in the notch show up here.")
            } else if filtered.isEmpty {
                placeholder("No matches", detail: "No conversation title contains “\(search)”.")
            } else {
                List(filtered, selection: $selection) { ConversationRow(record: $0) }
                    .listStyle(.sidebar)
                    .accessibilityLabel("Conversations")
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search titles", text: $search)
                .textFieldStyle(.plain)
                .accessibilityLabel("Search conversations by title")
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(10)
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        if let selected {
            VStack(alignment: .leading, spacing: 0) {
                Text(selected.title)
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
                    .padding([.horizontal, .top], 16).padding(.bottom, 8)
                Divider()
                transcript
            }
        } else {
            placeholder("Select a conversation", detail: "Pick one on the left to read it.")
        }
    }

    private var transcript: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(preview) { HistoryMessageRow(message: $0) }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay {
            if isLoadingPreview {
                ProgressView().controlSize(.small)
            } else if preview.isEmpty {
                Text("This conversation has no messages.").foregroundStyle(.secondary)
            }
        }
        .accessibilityLabel("Conversation transcript")
    }

    private func placeholder(_ title: String, detail: String) -> some View {
        VStack(spacing: 4) {
            Text(title).font(.headline)
            Text(detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            Text(message).font(.callout).lineLimit(2)
            Spacer()
            Button("Retry") { Task { await history.reload() } }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.red.opacity(0.12))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Error: \(message)")
    }

    // MARK: - Actions

    private func loadPreview() async {
        guard let id = selection else {
            preview = []
            return
        }
        isLoadingPreview = true
        let loaded = await history.messages(for: id)
        guard !Task.isCancelled else { return }
        preview = loaded
        isLoadingPreview = false
    }

    private func commitRename() {
        guard let id = renameTarget else { return }
        let title = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        renameTarget = nil
        guard !title.isEmpty else { return }
        Task {
            await history.rename(id: id, title: title)
            await history.reload()
        }
    }

    private func commitDelete() {
        guard let id = deleteTarget else { return }
        deleteTarget = nil
        if selection == id { selection = nil }
        Task {
            await history.delete(id: id)
            await history.reload()
        }
    }
}

private struct ConversationRow: View {
    let record: ConversationRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(record.title).lineLimit(1)
            Text(relative).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    // A formatted string, not `Text(date, style: .relative)`, which keeps redrawing on its own.
    private var relative: String {
        record.updatedAt.formatted(.relative(presentation: .named))
    }
}

private struct HistoryMessageRow: View {
    let message: ChatMessage

    var body: some View {
        switch message.role {
        case .user:
            Text(message.text)
                .textSelection(.enabled)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityLabel("You: \(message.text)")
        case .assistant:
            Text(MarkdownText.attributed(message.text))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("Freya: \(message.text)")
        case .error:
            Text(message.text)
                .foregroundStyle(.red)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("Error: \(message.text)")
        }
    }
}
