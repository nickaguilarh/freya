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

    let onAddCard: (String) -> Void
    let onEditCard: (BoardCard) -> Void
    let onDeleteCard: (UUID) -> Void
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
    @FocusState private var addFocused: Bool

    private var tint: Color { Color(boardHex: column.colorHex) ?? .secondary }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(cards) { card in
                        BoardCardView(card: card, isDone: column.isDone,
                                      onEdit: { onEditCard(card) },
                                      onDelete: { onDeleteCard(card.id) },
                                      onShare: onShareCard.map { share in { share(card) } })
                            .draggable(BoardCardDragItem(id: card.id))
                            .dropDestination(for: BoardCardDragItem.self) { items, _ in
                                // Reordering inside a column is off while filtering: the column drop appends.
                                guard !isFiltering, let item = items.first,
                                      let index = cards.firstIndex(where: { $0.id == card.id }) else { return false }
                                onDropCard(item.id, index)
                                return true
                            }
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
                    if !isFiltering { addArea }
                }
                .padding(8)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        .background(tint.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isTargeted ? Color.accentColor : Color.clear, lineWidth: 2)
        )
        .dropDestination(for: BoardCardDragItem.self) { items, _ in
            guard let item = items.first else { return false }
            onDropCard(item.id, totalCount)
            return true
        } isTargeted: { isTargeted = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(column.title) column, \(countText) cards")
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
            Menu {
                Button("Edit column…", systemImage: "slider.horizontal.3") { showSettings = true }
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

    @ViewBuilder private var addArea: some View {
        if isAdding {
            TextField("Card title", text: $newTitle)
                .textFieldStyle(.roundedBorder)
                .focused($addFocused)
                .onSubmit(commitNewCard)
                .onExitCommand(perform: cancelAdd)
                .accessibilityLabel("New card title")
        } else {
            Button {
                isAdding = true
                addFocused = true
            } label: {
                Label("Add card", systemImage: "plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4).padding(.vertical, 6)
            .accessibilityLabel("Add card to \(column.title)")
        }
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
