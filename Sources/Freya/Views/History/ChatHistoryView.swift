import SwiftUI

/// The chat history screen: conversations on the left, a read-only transcript on the right.
struct ChatHistoryView: View {
    let history: ChatHistorySession
    let onOpenInNotch: () -> Void

    @State private var selection: UUID?
    @State private var search = ""
    @State private var preview: [ChatMessage] = []
    @State private var exported = false
    @State private var isLoadingPreview = false
    @State private var renameTarget: UUID?
    @State private var renameText = ""
    @State private var deleteTarget: UUID?

    private enum Style {
        static let listWidth: CGFloat = 280
    }

    var body: some View {
        VStack(spacing: 0) {
            actionBar
            Divider()
            if let message = history.errorMessage { errorBanner(message) }
            HStack(spacing: 0) {
                sidebar.frame(width: Style.listWidth)
                Divider()
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task { await history.reload() }
        .task(id: selection) { await loadPreview() }
        .onChange(of: history.conversations) { _, items in
            // Drop a selection whose conversation no longer exists.
            if let selection, !items.contains(where: { $0.id == selection }) { self.selection = nil }
        }
        .alert("Rename conversation", isPresented: renameBinding) {
            TextField("Title", text: $renameText)
            Button("Rename") { commitRename() }
                .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete this conversation?", isPresented: deleteBinding, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { commitDelete() }
                .keyboardShortcut(.defaultAction)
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

    /// In the view, not a window toolbar: a toolbar makes the title bar taller and moves the traffic lights
    /// away from where every other section has them.
    private var actionBar: some View {
        HStack(spacing: 8) {
            Text("Chat history").font(.title3.weight(.semibold))
            Spacer()
            Button {
                history.startNew()
                onOpenInNotch()
            } label: {
                Label("New chat", systemImage: "square.and.pencil")
            }
            .keyboardShortcut("n")
            .help("Start a new chat in the notch (⌘N)")

            Button {
                guard let id = selection else { return }
                Task {
                    await history.open(id: id)
                    onOpenInNotch()
                }
            } label: {
                Label("Continue", systemImage: "arrow.up.forward.app")
            }
            .disabled(selection == nil)
            .keyboardShortcut(.return, modifiers: .command)
            .help("Continue this conversation in the notch (⌘↩)")

            Button {
                guard let selected else { return }
                Task {
                    let messages = await history.messages(for: selected.id)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(ChatExport.markdown(title: selected.title, messages: messages), forType: .string)
                    exported = true
                    try? await Task.sleep(for: .seconds(2))
                    exported = false
                }
            } label: {
                Label(exported ? "Copied" : "Export", systemImage: exported ? "checkmark" : "square.and.arrow.up")
            }
            .disabled(selection == nil)
            .keyboardShortcut("e")
            .help("Copy the whole conversation as Markdown (⌘E)")

            Button {
                guard let selected else { return }
                renameText = selected.title
                renameTarget = selected.id
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            .disabled(selection == nil)
            .keyboardShortcut("r")
            .help("Rename the conversation (⌘R)")

            Button {
                deleteTarget = selection
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .disabled(selection == nil)
            .keyboardShortcut(.delete, modifiers: .command)
            .help("Delete the conversation (⌘⌫)")
        }
        .buttonStyle(.bordered).controlSize(.large)
        .padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 10)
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
            VStack(alignment: .leading, spacing: 6) {
                Text(MarkdownText.attributed(message.text))
                    .textSelection(.enabled)
                    .accessibilityLabel("Freya: \(message.text)")
                if let context = message.context, !context.isEmpty { contextView(context) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .error:
            Text(message.text)
                .foregroundStyle(.red)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("Error: \(message.text)")
        }
    }
    /// What the AI did to produce this answer, by section: instructions, tools, and each call.
    private func contextView(_ context: String) -> some View {
        DisclosureGroup {
            RunContextView(context: context)
        } label: {
            Label("How this was produced", systemImage: "text.magnifyingglass").font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityLabel("Context of this answer")
    }
}

/// Reads the `## ` sections of a saved run context (see `AutomationRunTrace.chatContext`). A context saved in an
/// older format has no sections and is shown as plain text.
private struct RunContextView: View {
    let context: String

    private struct Section: Identifiable {
        let id = UUID()
        let title: String
        let body: String
    }

    private var sections: [Section] {
        let chunks = context.components(separatedBy: "\n## ")
        guard chunks.count > 1 else { return [] }
        return chunks.dropFirst().map { chunk in
            let lines = chunk.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            return Section(title: String(lines.first ?? ""), body: lines.count > 1 ? String(lines[1]).trimmingCharacters(in: .whitespacesAndNewlines) : "")
        }
    }

    var body: some View {
        let sections = sections
        VStack(alignment: .leading, spacing: 10) {
            if sections.isEmpty {
                mono(context)
            } else {
                ForEach(sections) { section in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(section.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        content(of: section)
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private func content(of section: Section) -> some View {
        if section.title.hasPrefix("Instructions") || section.title.hasPrefix("Failure") {
            Text(MarkdownText.attributed(section.body)).font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        } else if section.title.hasPrefix("Tool calls") {
            ForEach(calls(in: section.body), id: \.self) { call in
                Text(call).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.background.opacity(0.5), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        } else {
            // Tool names: the long provider prefix is noise, keep what comes after `__`.
            let names = section.body.split(separator: "\n").map { $0.components(separatedBy: "__").last ?? String($0) }
            Text(names.joined(separator: "  ·  ")).font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// One block per call: a line `N. name` followed by its indented args and result.
    private func calls(in body: String) -> [String] {
        var result: [String] = []
        for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.first?.isNumber == true { result.append(String(line)) } else if !result.isEmpty { result[result.count - 1] += "\n" + line }
        }
        return result
    }

    private func mono(_ text: String) -> some View {
        Text(text).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
    }
}
