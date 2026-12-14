import SwiftUI

/// One kanban column: header with menu, draggable cards, inline "add card".
struct BoardColumnView: View {
    let column: BoardColumn
    /// Cards to show (already filtered by the session).
    let cards: [BoardCard]
    /// All cards of the column, filtered or not.
    let totalCount: Int
    let isFiltering: Bool
    let isOverLimit: Bool
    let canMoveLeft: Bool
    let canMoveRight: Bool
    let canDelete: Bool
    /// Columns of the board, for the cards' "Move to" menu.
    let boardColumns: [BoardColumn]
    /// Checklist progress of a card (0...1), `nil` when it has no items.
    let progressOf: (UUID) -> Double?
    /// The next checklist item still to do on a card, and the tick that completes it.
    let nextItemOf: (UUID) -> ChecklistItem?
    let onToggleItem: (UUID) -> Void
    let checklistOf: (UUID) -> [ChecklistItem]
    let historyOf: (UUID) async -> [CardActivity]

    let onAddCard: (String) -> Void
    let onEditCard: (BoardCard) -> Void
    let onDeleteCard: (UUID) -> Void
    /// Card id and destination column (appended at the end).
    let onMoveCardTo: (UUID, UUID) -> Void
    let onSetPriority: (BoardCard, Int) -> Void
    /// Card and offset (-1 up, +1 down) inside the column.
    let onShiftCard: (BoardCard, Int) -> Void
    let onSortByPriority: () -> Void
    var onShareCard: ((BoardCard) -> Void)?
    /// Dropped card id and target index inside this column (before the move).
    let onDropCard: (UUID, Int) -> Void
    let onRename: (String) -> Void
    let onColor: (String?) -> Void
    let onIsDone: (Bool) -> Void
    let onWIPLimit: (Int?) -> Void
    let onMove: (Int) -> Void
    let onDelete: () -> Void

    @State private var isAdding = false
    @State private var newTitle = ""
    @State private var showSettings = false
    @State private var isTargeted = false
    /// Card under the drag; the insertion line shows above it.
    @State private var dropBefore: UUID?
    @FocusState private var addFocused: Bool

    private var tint: Color { Color(boardHex: column.colorHex) ?? .secondary }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                        cardRow(card, index: index)
                    }
                    if cards.isEmpty && isFiltering {
                        Text("No matches")
                            .font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 60)
                    } else if cards.isEmpty && !isAdding {
                        Text("No cards")
                            .font(.caption).foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, minHeight: 60)
                    }
                    if isTargeted && dropBefore == nil && !cards.isEmpty { insertionLine }
                    if isAdding && !isFiltering { addArea }
                }
                .padding(8)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
        .background(tint.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(isTargeted ? Color.accentColor : Color.primary.opacity(0.1),
                              lineWidth: isTargeted ? 2 : 1)
        )
        .dropDestination(for: BoardCardDragItem.self) { items, _ in
            guard let item = items.first else { return false }
            onDropCard(item.id, totalCount)
            return true
        } isTargeted: { isTargeted = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(column.title) column, \(countText) cards")
    }

    // MARK: Cards

    private func cardRow(_ card: BoardCard, index: Int) -> some View {
        let actions = BoardCardActions(
            edit: { onEditCard(card) },
            delete: { onDeleteCard(card.id) },
            share: onShareCard.map { share in { share(card) } },
            moveTo: { onMoveCardTo(card.id, $0) },
            setPriority: { onSetPriority(card, $0) },
            moveUp: !isFiltering && index > 0 ? { onShiftCard(card, -1) } : nil,
            moveDown: !isFiltering && index < cards.count - 1 ? { onShiftCard(card, 1) } : nil)
        return VStack(spacing: 4) {
            if dropBefore == card.id { insertionLine }
            BoardCardView(card: card, isDone: column.isDone, progress: progressOf(card.id), columns: boardColumns, actions: actions,
                          nextItem: nextItemOf(card.id), onToggleItem: onToggleItem,
                          items: checklistOf(card.id), loadHistory: historyOf)
        }
        .draggable(BoardCardDragItem(id: card.id))
        .dropDestination(for: BoardCardDragItem.self) { items, _ in
            // Reordering inside a column is off while filtering: the column drop appends.
            guard !isFiltering, let item = items.first else { return false }
            onDropCard(item.id, index)
            return true
        } isTargeted: { targeted in
            if targeted && !isFiltering { dropBefore = card.id } else if dropBefore == card.id { dropBefore = nil }
        }
    }

    private var insertionLine: some View {
        Capsule().fill(Color.accentColor).frame(height: 3)
            .padding(.horizontal, 2)
            .accessibilityHidden(true)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Circle().fill(tint).frame(width: 10, height: 10).accessibilityHidden(true)
            Text(column.title).font(.headline).lineLimit(1)
            if column.isDone {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    .accessibilityLabel("Done column")
            }
            badge
            Spacer(minLength: 0)
            if !isFiltering { addButton }
            Menu {
                Button("Edit column…", systemImage: "slider.horizontal.3") { showSettings = true }
                Divider()
                Button("Sort by priority", systemImage: "flag.fill", action: onSortByPriority)
                    .disabled(isFiltering || totalCount < 2)
                Divider()
                Button("Move left", systemImage: "arrow.left") { onMove(-1) }.disabled(!canMoveLeft)
                Button("Move right", systemImage: "arrow.right") { onMove(1) }.disabled(!canMoveRight)
                Divider()
                Button("Delete column…", systemImage: "trash", role: .destructive, action: onDelete)
                    .disabled(!canDelete)
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Column options for \(column.title)")
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .popover(isPresented: $showSettings, arrowEdge: .bottom) {
            ColumnSettingsPopover(column: column, onRename: onRename, onColor: onColor,
                                  onIsDone: onIsDone, onWIPLimit: onWIPLimit)
        }
    }

    private var countText: String { isFiltering ? "\(cards.count) of \(totalCount)" : "\(totalCount)" }

    private var badge: some View {
        let text = isFiltering ? countText
            : (column.wipLimit.map { "\(totalCount)/\($0)" } ?? "\(totalCount)")
        return Text(text)
            .font(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(isOverLimit ? Color.white : Color.secondary)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(isOverLimit ? Color.orange : Color.secondary.opacity(0.15), in: Capsule())
            .accessibilityLabel(isOverLimit
                ? "\(totalCount) cards, over the limit of \(column.wipLimit ?? 0)"
                : "\(countText) cards")
    }

    // MARK: Add card

    private var addButton: some View {
        Button {
            isAdding = true
            addFocused = true
        } label: {
            Image(systemName: "plus")
                .font(.caption.weight(.bold))
                .frame(width: 24, height: 24)
                .background(Color.primary.opacity(0.1), in: Circle())
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.12)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Add card")
        .accessibilityLabel("Add card to \(column.title)")
    }

    private var addArea: some View {
        TextField("Card title", text: $newTitle)
            .textFieldStyle(.roundedBorder)
            .focused($addFocused)
            .onAppear { addFocused = true }
            .onSubmit(commitNewCard)
            .onExitCommand(perform: cancelAdd)
            .accessibilityLabel("New card title")
    }

    private func commitNewCard() {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty {
            cancelAdd()
        } else {
            onAddCard(title)
            newTitle = ""
            addFocused = true
        }
    }

    private func cancelAdd() {
        newTitle = ""
        isAdding = false
    }
}
