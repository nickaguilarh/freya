import SwiftUI

/// Customizable kanban board: scrolling columns, drag and drop cards, card editor window.
struct BoardView: View {
    let session: BoardSession
    let onShareCard: ((BoardCard) -> Void)?

    @State private var editor = CardEditorWindowPresenter()
    @State private var isEditingBoard = false
    @State private var confirmDeleteBoard = false
    @State private var pendingDelete: BoardColumn?

    init(session: BoardSession, onShareCard: ((BoardCard) -> Void)? = nil) {
        self.session = session
        self.onShareCard = onShareCard
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let message = session.errorMessage { errorBanner(message) }
            if session.isLoaded && session.columns.isEmpty {
                emptyState
            } else {
                board
            }
        }
        .task { await session.load() }
        .onDisappear { editor.close() }
        .sheet(isPresented: $isEditingBoard) { BoardEditorSheet(session: session) }
        .confirmationDialog("Delete board", isPresented: $confirmDeleteBoard, titleVisibility: .visible) {
            Button("Delete board and its tasks", role: .destructive) {
                if let id = session.selectedBoardID { Task { await session.deleteBoard(id: id) } }
            }
            .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\"\(session.selectedBoard?.title ?? "")\" and its \(session.total) tasks will be deleted.")
        }
        .confirmationDialog(deleteTitle, isPresented: deleteBinding, titleVisibility: .visible, presenting: pendingDelete) { column in
            ForEach(session.columns.filter { $0.id != column.id }) { target in
                Button("Move cards to \(target.title)") { delete(column, moveTo: target.id) }
            }
            Button("Delete cards too", role: .destructive) { delete(column, moveTo: nil) }
            Button("Cancel", role: .cancel) {}
        } message: { column in
            Text("\"\(column.title)\" has \(session.cards(in: column.id).count) cards. Where should they go?")
        }
    }

    // MARK: Board

    private static let minColumnWidth: CGFloat = 220
    private static let gap: CGFloat = 9

    /// Columns share the width; below the minimum the board scrolls horizontally.
    private var board: some View {
        GeometryReader { proxy in
            let count = CGFloat(max(session.columns.count, 1))
            let fit = (proxy.size.width - 28 - Self.gap * (count - 1)) / count
            let width = max(Self.minColumnWidth, fit)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: Self.gap) {
                    ForEach(Array(session.columns.enumerated()), id: \.element.id) { index, column in
                        columnView(column, index: index).frame(width: width)
                    }
                }
                .padding(.horizontal, 14).padding(.bottom, 14)
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Text("Tasks ›").font(.caption).foregroundStyle(.secondary)
            Text(session.selectedBoard?.title ?? "").font(.system(size: 17, weight: .bold)).lineLimit(1)
            if session.isFiltering {
                Text("\(session.visibleTotal) of \(session.total) tasks")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 9).padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
            }
            Spacer(minLength: 8)
            boardMenu
            Button(action: newTask) {
                Label("New task", systemImage: "plus").font(.callout.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .disabled(session.columns.isEmpty)
            .keyboardShortcut("n")
            .help("New task (⌘N)")
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 12)
    }

    private var boardMenu: some View {
        Menu {
            Button("Edit board…", systemImage: "slider.horizontal.3") { isEditingBoard = true }
                .keyboardShortcut("e")
            Divider()
            Button("Delete board…", systemImage: "trash", role: .destructive) { confirmDeleteBoard = true }
                .disabled(session.boards.count <= 1)
        } label: {
            Image(systemName: "ellipsis").frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(session.selectedBoardID == nil)
        .accessibilityLabel("Board options")
    }

    private func columnView(_ column: BoardColumn, index: Int) -> some View {
        let id = column.id
        return BoardColumnView(
            column: column,
            cards: session.visibleCards(in: id),
            totalCount: session.totalCount(in: id),
            isFiltering: session.isFiltering,
            isOverLimit: session.isOverLimit(id),
            canMoveLeft: index > 0,
            canMoveRight: index < session.columns.count - 1,
            canDelete: session.columns.count > 1,
            boardColumns: session.columns,
            progressOf: { session.progress(of: $0) },
            nextItemOf: { session.nextChecklistItem(of: $0) },
            onToggleItem: { id in Task { await session.toggleChecklistItem(id: id) } },
            checklistOf: { session.checklist(for: $0) },
            historyOf: { await session.history(of: $0) },
            onAddCard: { title in Task { await session.addCard(title: title, to: id) } },
            onEditCard: { edit($0, isNew: false) },
            onDeleteCard: { cardID in Task { await session.deleteCard(id: cardID) } },
            onMoveCardTo: { cardID, target in move(cardID, to: target) },
            onSetPriority: { card, value in setPriority(card, value) },
            onShiftCard: { card, delta in shift(card, by: delta) },
            onSortByPriority: { sortByPriority(id) },
            onShareCard: onShareCard,
            onDropCard: { cardID, index in drop(cardID, onto: id, at: index) },
            onRename: { title in Task { await session.renameColumn(id: id, title: title) } },
            onColor: { hex in Task { await session.setColumnColor(id: id, hex: hex) } },
            onIsDone: { value in Task { await session.setColumnIsDone(id: id, value) } },
            onWIPLimit: { limit in Task { await session.setWIPLimit(id: id, limit) } },
            onMove: { delta in Task { await session.moveColumn(id: id, to: index + delta) } },
            onDelete: { requestDelete(column) })
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No columns yet", systemImage: "rectangle.split.3x1")
        } description: {
            Text("Edit the board to add its first column.")
        } actions: {
            Button("Edit board…") { isEditingBoard = true }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorBanner(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.callout)
            .foregroundStyle(.white)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red)
            .accessibilityLabel("Error: \(message)")
    }

    // MARK: Actions

    private func newTask() {
        guard let column = session.columns.first else { return }
        let date = Date()
        edit(BoardCard(id: UUID(), columnID: column.id, title: "", notes: "", priority: 0, dueDate: nil,
                       labels: [], position: 0, createdAt: date, updatedAt: date), isNew: true)
    }

    private func edit(_ card: BoardCard, isNew: Bool) {
        editor.show(card: card, isNew: isNew, board: session,
                    onSave: { updated in save(updated, isNew: isNew) },
                    onDelete: { id in
                        if !isNew { Task { await session.deleteCard(id: id) } }
                    })
    }

    /// Existing cards update in place; a new one is added to the first column, then given its details.
    private func save(_ card: BoardCard, isNew: Bool) {
        guard isNew else {
            Task { await session.updateCard(card) }
            return
        }
        let columnID = card.columnID
        Task {
            let known = Set(session.cards(in: columnID).map(\.id))
            await session.addCard(title: card.title, to: columnID)
            guard var created = session.cards(in: columnID).first(where: { !known.contains($0.id) }) else { return }
            created.notes = card.notes
            created.priority = card.priority
            created.dueDate = card.dueDate
            created.labels = card.labels
            await session.updateCard(created)
        }
    }

    private func move(_ cardID: UUID, to columnID: UUID) {
        Task { await session.moveCard(id: cardID, to: columnID, at: session.cards(in: columnID).count) }
    }

    private func setPriority(_ card: BoardCard, _ value: Int) {
        var updated = card
        updated.priority = value
        Task { await session.updateCard(updated) }
    }

    /// Moves a card one slot up (-1) or down (+1) inside its column.
    private func shift(_ card: BoardCard, by delta: Int) {
        let siblings = session.cards(in: card.columnID)
        guard let index = siblings.firstIndex(where: { $0.id == card.id }),
              siblings.indices.contains(index + delta) else { return }
        Task { await session.moveCard(id: card.id, to: card.columnID, at: index + delta) }
    }

    /// High to low, keeping the current order between equal priorities.
    private func sortByPriority(_ columnID: UUID) {
        let sorted = session.cards(in: columnID).enumerated()
            .sorted { ($0.element.priority, $1.offset) > ($1.element.priority, $0.offset) }
            .map(\.element.id)
        Task {
            for (index, id) in sorted.enumerated() {
                await session.moveCard(id: id, to: columnID, at: index)
            }
        }
    }

    /// `index` is the slot before the move; moving down inside the same column shifts it by one.
    private func drop(_ cardID: UUID, onto columnID: UUID, at index: Int) {
        var target = index
        if let card = session.cards.first(where: { $0.id == cardID }), card.columnID == columnID {
            let siblings = session.cards(in: columnID)
            if let from = siblings.firstIndex(where: { $0.id == cardID }), from < index { target -= 1 }
        }
        Task { await session.moveCard(id: cardID, to: columnID, at: target) }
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

    private var deleteTitle: String { "Delete column" }

    private var deleteBinding: Binding<Bool> {
        Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })
    }
}
