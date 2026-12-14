import SwiftUI

/// Form to edit a card's title, notes, priority, due date and labels. Shown in a movable window
/// (`CardEditorWindowPresenter`), not a sheet, so the user can drag it out of the way.
struct CardEditorSheet: View {
    @State private var draft: BoardCard
    @State private var hasDueDate: Bool
    @State private var newLabel = ""
    @State private var newItem = ""
    @State private var confirmDiscard = false
    @State private var isRewriting = false
    @State private var rewriteError: String?
    private let original: BoardCard
    @FocusState private var titleFocused: Bool
    @FocusState private var newItemFocused: Bool

    /// Checklist edits go straight to the session; they are not part of Save/Cancel.
    let board: BoardSession
    let isNew: Bool
    let onSave: (BoardCard) -> Void
    let onDelete: (UUID) -> Void
    let onCancel: () -> Void

    init(card: BoardCard,
         isNew: Bool = false,
         board: BoardSession,
         onSave: @escaping (BoardCard) -> Void,
         onDelete: @escaping (UUID) -> Void,
         onCancel: @escaping () -> Void) {
        _draft = State(initialValue: card)
        original = card
        _hasDueDate = State(initialValue: card.dueDate != nil)
        self.board = board
        self.isNew = isNew
        self.onSave = onSave
        self.onDelete = onDelete
        self.onCancel = onCancel
    }

    private var trimmedTitle: String { draft.title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    TextField("Task title", text: $draft.title, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.title3.weight(.semibold))
                        .lineLimit(1...3)
                        .focused($titleFocused)
                        .accessibilityLabel("Card title")
                    if board.canRewriteCards { rewriteRow }
                    field("Notes") { notesEditor }
                    field("Priority") { priorityPicker }
                    checklistSection
                    field("Due date") { dueRow }
                    field("Labels") { labelsEditor }
                }
                .padding(20)
            }
            Divider()
            footer
        }
        .frame(width: 440, height: 560)
        .onAppear { titleFocused = true }
        .discardChangesConfirmation(isPresented: $confirmDiscard, onDiscard: onCancel)
    }

    // MARK: Fields

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    // MARK: Checklist

    @ViewBuilder private var checklistSection: some View {
        if isNew {
            field("Checklist") {
                Text("Save the task to add a checklist.").font(.callout).foregroundStyle(.tertiary)
            }
        } else {
            let items = board.checklist(for: draft.id)
            field("Checklist") {
                VStack(alignment: .leading, spacing: 8) {
                    if let progress = board.progress(of: draft.id) {
                        HStack(spacing: 8) {
                            BoardProgressBar(value: progress, tint: progress >= 1 ? .green : .orange)
                            Text("\(Int((progress * 100).rounded()))%")
                                .font(.caption.weight(.medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Checklist progress \(Int((progress * 100).rounded())) percent")
                    }
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        ChecklistRow(item: item, index: index, count: items.count, board: board)
                    }
                    TextField("Add an item and press Return", text: $newItem)
                        .textFieldStyle(.roundedBorder)
                        .focused($newItemFocused)
                        .onSubmit(commitItem)
                        .accessibilityLabel("New checklist item")
                }
            }
        }
    }

    private func commitItem() {
        let text = newItem.trimmingCharacters(in: .whitespacesAndNewlines)
        newItem = ""
        newItemFocused = true
        guard !text.isEmpty else { return }
        let id = draft.id
        Task { await board.addChecklistItem(text: text, to: id) }
    }

    private var rewriteRow: some View {
        HStack(spacing: 8) {
            Button(action: rewrite) {
                Label("Rewrite with AI", systemImage: "sparkles")
            }
            .controlSize(.small)
            .disabled(isRewriting || (trimmedTitle.isEmpty && draft.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            .accessibilityLabel("Rewrite title, notes and subtasks with AI")
            if isRewriting { ProgressView().controlSize(.small) }
            if let rewriteError {
                Text(rewriteError).font(.caption).foregroundStyle(.red).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
    }

    /// Replaces the draft's title and notes (saved with Save, discarded by Cancel). Subtasks are renamed at once, like
    /// every checklist edit.
    private func rewrite() {
        isRewriting = true
        rewriteError = nil
        let (title, notes) = (draft.title, draft.notes)
        Task {
            defer { isRewriting = false }
            do {
                let result = try await board.rewriteCard(id: draft.id, title: title, notes: notes)
                if result.title == title.trimmingCharacters(in: .whitespacesAndNewlines),
                   result.notes == notes.trimmingCharacters(in: .whitespacesAndNewlines) {
                    rewriteError = "The assistant returned the same text."
                }
                draft.title = result.title
                draft.notes = result.notes
            } catch {
                rewriteError = error.localizedDescription
            }
        }
    }

    private var notesEditor: some View {
        TextEditor(text: $draft.notes)
            .font(.body)
            .scrollContentBackground(.hidden)
            .padding(6)
            .frame(height: 130)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12)))
            .overlay(alignment: .topLeading) {
                if draft.notes.isEmpty {
                    Text("Add details, links or context")
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 11).padding(.vertical, 7)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityLabel("Card notes")
    }

    private var priorityPicker: some View {
        HStack(spacing: 6) {
            ForEach(0...3, id: \.self) { value in
                let selected = draft.priority == value
                let tint = BoardPriority.color(value)
                Button {
                    draft.priority = value
                } label: {
                    Label(BoardPriority.name(value), systemImage: value == 0 ? "flag.slash" : "flag.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.callout)
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                        .foregroundStyle(selected ? Color.white : tint)
                        .background(selected ? tint.opacity(value == 0 ? 0.55 : 1) : tint.opacity(0.14),
                                    in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(BoardPriority.name(value)) priority")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private var dueRow: some View {
        HStack(spacing: 8) {
            Toggle("Set due date", isOn: $hasDueDate).toggleStyle(.switch).labelsHidden()
                .accessibilityLabel("Due date")
            if hasDueDate {
                DatePicker("Due", selection: dueBinding, displayedComponents: .date)
                    .labelsHidden()
                    .accessibilityLabel("Due date")
                Button("Today") { setDue(daysFromNow: 0) }
                Button("Tomorrow") { setDue(daysFromNow: 1) }
                Button("Next week") { setDue(daysFromNow: 7) }
            } else {
                Text("No due date").foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .controlSize(.small)
    }

    private var labelsEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !draft.labels.isEmpty {
                FlowLayout(spacing: 5) {
                    ForEach(draft.labels, id: \.self) { label in
                        HStack(spacing: 3) {
                            BoardChip(text: label)
                            Button {
                                draft.labels.removeAll { $0 == label }
                            } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove label \(label)")
                        }
                    }
                }
            }
            TextField("Add a label and press Return", text: $newLabel)
                .textFieldStyle(.roundedBorder)
                .onSubmit(commitLabel)
                .onChange(of: newLabel) { _, value in
                    if value.contains(",") { commitLabel() }
                }
                .accessibilityLabel("New label")
        }
    }

    private var footer: some View {
        HStack {
            if !isNew {
                Button("Delete", role: .destructive) { onDelete(draft.id) }
                    .accessibilityLabel("Delete card")
            }
            Spacer()
            Button("Cancel") { if draft == original { onCancel() } else { confirmDiscard = true } }
                .keyboardShortcut(.cancelAction)
            Button(isNew ? "Add task" : "Save", action: save)
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedTitle.isEmpty)
        }
        .padding(12)
    }

    // MARK: Actions

    private var dueBinding: Binding<Date> {
        Binding(get: { draft.dueDate ?? Date() }, set: { draft.dueDate = $0 })
    }

    private func setDue(daysFromNow days: Int) {
        draft.dueDate = Calendar.current.date(byAdding: .day, value: days, to: Date())
    }

    private func commitLabel() {
        let parts = newLabel.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        for part in parts where !draft.labels.contains(where: { $0.caseInsensitiveCompare(part) == .orderedSame }) {
            draft.labels.append(part)
        }
        newLabel = ""
    }

    private func save() {
        commitLabel()
        var card = draft
        card.title = trimmedTitle
        card.dueDate = hasDueDate ? (draft.dueDate ?? Date()) : nil
        onSave(card)
    }
}

/// Payload carried by a drag of a checklist item.
private struct ChecklistDragItem: Codable, Transferable {
    let id: UUID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json)
    }
}

/// One checklist item: checkbox, inline editable text, delete. Drag or use the menu to reorder.
private struct ChecklistRow: View {
    let item: ChecklistItem
    let index: Int
    let count: Int
    let board: BoardSession

    @State private var text: String
    @State private var isTargeted = false
    @FocusState private var focused: Bool

    init(item: ChecklistItem, index: Int, count: Int, board: BoardSession) {
        self.item = item
        self.index = index
        self.count = count
        self.board = board
        _text = State(initialValue: item.text)
    }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                Task { await board.toggleChecklistItem(id: item.id) }
            } label: {
                Image(systemName: item.isDone ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(item.isDone ? Color.green : Color.secondary)
                    .imageScale(.large)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.isDone ? "Mark \(item.text) not done" : "Mark \(item.text) done")

            TextField("Item", text: $text)
                .textFieldStyle(.plain)
                .strikethrough(item.isDone, color: .secondary)
                .foregroundStyle(item.isDone ? .secondary : .primary)
                .focused($focused)
                .onSubmit(commit)
                .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
                .onChange(of: item.text) { _, value in if !focused { text = value } }
                .accessibilityLabel("Checklist item")

            Button {
                Task { await board.deleteChecklistItem(id: item.id) }
            } label: {
                Image(systemName: "xmark").font(.caption).foregroundStyle(.secondary)
                    .frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Delete item")
            .accessibilityLabel("Delete \(item.text)")
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
        .overlay(alignment: .top) {
            if isTargeted { Capsule().fill(Color.accentColor).frame(height: 2) }
        }
        .draggable(ChecklistDragItem(id: item.id))
        .dropDestination(for: ChecklistDragItem.self) { items, _ in
            guard let dropped = items.first, dropped.id != item.id else { return false }
            let target = index
            Task { await board.moveChecklistItem(id: dropped.id, to: target) }
            return true
        } isTargeted: { isTargeted = $0 }
        .contextMenu {
            Button("Move up", systemImage: "arrow.up") { move(to: index - 1) }.disabled(index == 0)
            Button("Move down", systemImage: "arrow.down") { move(to: index + 1) }.disabled(index >= count - 1)
        }
        .accessibilityAction(named: "Move up") { if index > 0 { move(to: index - 1) } }
        .accessibilityAction(named: "Move down") { if index < count - 1 { move(to: index + 1) } }
    }

    private func move(to target: Int) {
        Task { await board.moveChecklistItem(id: item.id, to: target) }
    }

    private func commit() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            text = item.text
        } else if trimmed != item.text {
            Task { await board.renameChecklistItem(id: item.id, text: trimmed) }
        }
    }
}
