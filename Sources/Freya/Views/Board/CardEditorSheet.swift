import SwiftUI

/// Sheet to edit a card's title, notes, priority, due date and labels.
struct CardEditorSheet: View {
    @State private var draft: BoardCard
    @State private var labelsText: String
    @State private var hasDueDate: Bool

    let isNew: Bool
    let onSave: (BoardCard) -> Void
    let onDelete: (UUID) -> Void
    let onCancel: () -> Void

    init(card: BoardCard,
         isNew: Bool = false,
         onSave: @escaping (BoardCard) -> Void,
         onDelete: @escaping (UUID) -> Void,
         onCancel: @escaping () -> Void) {
        _draft = State(initialValue: card)
        _labelsText = State(initialValue: card.labels.joined(separator: ", "))
        _hasDueDate = State(initialValue: card.dueDate != nil)
        self.isNew = isNew
        self.onSave = onSave
        self.onDelete = onDelete
        self.onCancel = onCancel
    }

    private var trimmedTitle: String { draft.title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("Title", text: $draft.title)
                    .accessibilityLabel("Card title")

                VStack(alignment: .leading, spacing: 4) {
                    Text("Notes").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $draft.notes)
                        .font(.body)
                        .frame(minHeight: 90)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                        .accessibilityLabel("Card notes")
                }

                Picker("Priority", selection: $draft.priority) {
                    ForEach(0...3, id: \.self) { Text(BoardPriority.name($0)).tag($0) }
                }
                .accessibilityLabel("Priority")

                Toggle("Due date", isOn: $hasDueDate)
                if hasDueDate {
                    DatePicker("Due", selection: dueBinding, displayedComponents: .date)
                        .accessibilityLabel("Due date")
                }

                TextField("Labels", text: $labelsText, prompt: Text("design, bug, urgent"))
                    .accessibilityLabel("Labels, separated by commas")
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                if !isNew {
                    Button("Delete", role: .destructive) { onDelete(draft.id) }
                        .accessibilityLabel("Delete card")
                }
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedTitle.isEmpty)
            }
            .padding(12)
        }
        .frame(width: 420, height: 460)
    }

    private var dueBinding: Binding<Date> {
        Binding(get: { draft.dueDate ?? Date() }, set: { draft.dueDate = $0 })
    }

    private func save() {
        var card = draft
        card.title = trimmedTitle
        card.dueDate = hasDueDate ? (draft.dueDate ?? Date()) : nil
        card.labels = labelsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        onSave(card)
    }
}
