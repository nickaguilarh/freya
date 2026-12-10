import SwiftUI

/// Edits the selected board: its name and color, and its columns (add, rename, color, done flag,
/// WIP limit, reorder, delete). Changes apply immediately through the session.
struct BoardEditorSheet: View {
    let session: BoardSession
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var newColumn = ""
    @State private var pendingDelete: BoardColumn?
    @State private var confirmDeleteBoard = false
    @FocusState private var newColumnFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Edit board").font(.headline).padding([.horizontal, .top], 20).padding(.bottom, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    boardSection
                    columnsSection
                }
                .padding(.horizontal, 20).padding(.bottom, 12)
            }
            Divider()
            footer
        }
        .frame(width: 480, height: 520)
        .onAppear { title = session.selectedBoard?.title ?? "" }
        .confirmationDialog("Delete column", isPresented: deleteBinding, titleVisibility: .visible, presenting: pendingDelete) { column in
            ForEach(session.columns.filter { $0.id != column.id }) { target in
                Button("Move cards to \(target.title)") { delete(column, moveTo: target.id) }
            }
            Button("Delete cards too", role: .destructive) { delete(column, moveTo: nil) }
            Button("Cancel", role: .cancel) {}
        } message: { column in
            Text("\"\(column.title)\" has \(session.cards(in: column.id).count) cards. Where should they go?")
        }
        .confirmationDialog("Delete board", isPresented: $confirmDeleteBoard, titleVisibility: .visible) {
            Button("Delete board and its tasks", role: .destructive) {
                if let id = session.selectedBoardID { Task { await session.deleteBoard(id: id) } }
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\"\(session.selectedBoard?.title ?? "")\" and its \(session.total) tasks will be deleted.")
        }
    }

    // MARK: Board

    private var boardSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Board")
            TextField("Board name", text: $title)
                .textFieldStyle(.roundedBorder)
                .onSubmit(commitTitle)
                .accessibilityLabel("Board name")
            HStack(spacing: 6) {
                swatch(name: "Default", hex: nil, color: .secondary)
                ForEach(BoardPalette.swatches) { item in
                    swatch(name: item.name, hex: item.hex, color: Color(boardHex: item.hex) ?? .secondary)
                }
            }
        }
    }

    private func swatch(name: String, hex: String?, color: Color) -> some View {
        let selected = session.selectedBoard?.colorHex?.uppercased() == hex?.uppercased()
        return Button {
            guard let id = session.selectedBoardID else { return }
            Task { await session.setBoardColor(id: id, hex: hex) }
        } label: {
            ZStack {
                Circle().fill(color.opacity(hex == nil ? 0.25 : 1))
                if selected { Image(systemName: "checkmark").font(.caption2.bold()).foregroundStyle(.white) }
            }
            .frame(width: 20, height: 20)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name) color")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Columns

    private var columnsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Columns")
            ForEach(Array(session.columns.enumerated()), id: \.element.id) { index, column in
                BoardEditorColumnRow(column: column,
                                     canMoveUp: index > 0,
                                     canMoveDown: index < session.columns.count - 1,
                                     canDelete: session.columns.count > 1,
                                     session: session,
                                     index: index,
                                     onDelete: { requestDelete(column) })
            }
            HStack(spacing: 8) {
                TextField("New column name", text: $newColumn)
                    .textFieldStyle(.roundedBorder)
                    .focused($newColumnFocused)
                    .onSubmit(addColumn)
                    .accessibilityLabel("New column name")
                Button("Add column", systemImage: "plus", action: addColumn)
                    .disabled(newColumn.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private var footer: some View {
        HStack {
            Button("Delete board…", role: .destructive) { confirmDeleteBoard = true }
                .disabled(session.boards.count <= 1)
            Spacer()
            Button("Done") { commitTitle(); dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(14)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
    }

    // MARK: Actions

    private func commitTitle() {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let id = session.selectedBoardID, trimmed != session.selectedBoard?.title else { return }
        Task { await session.renameBoard(id: id, title: trimmed) }
    }

    private func addColumn() {
        let name = newColumn.trimmingCharacters(in: .whitespacesAndNewlines)
        newColumn = ""
        guard !name.isEmpty else { return }
        Task { await session.addColumn(title: name) }
        newColumnFocused = true
    }

    private func requestDelete(_ column: BoardColumn) {
        if session.cards(in: column.id).isEmpty {
            delete(column, moveTo: nil)
        } else {
            pendingDelete = column
        }
    }

    private func delete(_ column: BoardColumn, moveTo target: UUID?) {
        pendingDelete = nil
        Task { await session.deleteColumn(id: column.id, moveCardsTo: target) }
    }

    private var deleteBinding: Binding<Bool> {
        Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })
    }
}

/// One editable column in `BoardEditorSheet`: name, settings popover, reorder and delete.
private struct BoardEditorColumnRow: View {
    let column: BoardColumn
    let canMoveUp: Bool
    let canMoveDown: Bool
    let canDelete: Bool
    let session: BoardSession
    let index: Int
    let onDelete: () -> Void

    @State private var title: String
    @State private var showSettings = false

    init(column: BoardColumn, canMoveUp: Bool, canMoveDown: Bool, canDelete: Bool,
         session: BoardSession, index: Int, onDelete: @escaping () -> Void) {
        self.column = column
        self.canMoveUp = canMoveUp
        self.canMoveDown = canMoveDown
        self.canDelete = canDelete
        self.session = session
        self.index = index
        self.onDelete = onDelete
        _title = State(initialValue: column.title)
    }

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(Color(boardHex: column.colorHex) ?? .secondary).frame(width: 9, height: 9)
            TextField("Column name", text: $title)
                .textFieldStyle(.roundedBorder)
                .onSubmit(commitTitle)
                .accessibilityLabel("Column name")
            if column.isDone {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help("Done column")
            }
            iconButton("chevron.up", "Move up", enabled: canMoveUp) { move(-1) }
            iconButton("chevron.down", "Move down", enabled: canMoveDown) { move(1) }
            iconButton("slider.horizontal.3", "Column settings", enabled: true) { showSettings = true }
                .popover(isPresented: $showSettings) { settings }
            iconButton("trash", "Delete column", enabled: canDelete, action: onDelete)
        }
        .onChange(of: column.title) { _, value in title = value }
    }

    private var settings: some View {
        let id = column.id
        return ColumnSettingsPopover(
            column: column,
            onRename: { name in Task { await session.renameColumn(id: id, title: name) } },
            onColor: { hex in Task { await session.setColumnColor(id: id, hex: hex) } },
            onIsDone: { value in Task { await session.setColumnIsDone(id: id, value) } },
            onWIPLimit: { limit in Task { await session.setWIPLimit(id: id, limit) } })
    }

    private func iconButton(_ symbol: String, _ label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 20, height: 20) }
            .buttonStyle(.borderless)
            .disabled(!enabled)
            .accessibilityLabel(label)
    }

    private func commitTitle() {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { title = column.title; return }
        if trimmed != column.title { Task { await session.renameColumn(id: column.id, title: trimmed) } }
    }

    private func move(_ delta: Int) {
        Task { await session.moveColumn(id: column.id, to: index + delta) }
    }
}
