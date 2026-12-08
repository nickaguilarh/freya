import Foundation
import Observation

/// Use cases of the kanban board: seeding, card and column CRUD, moves and reindexing.
/// Local state is updated first and every change is then persisted through the `BoardStore`.
/// If the store fails, `errorMessage` is set and the state is re-read from the store.
@Observable
@MainActor
final class BoardSession {
    private(set) var boards: [Board] = []
    private(set) var selectedBoardID: UUID?
    /// Every column and card of every board. `columns` and `cards` expose the selected board's.
    private(set) var allColumns: [BoardColumn] = []
    private(set) var allCards: [BoardCard] = []
    private(set) var isLoaded = false
    private(set) var errorMessage: String?
    /// Free-text filter (case and diacritic insensitive) over title, notes and labels.
    var query = ""
    var lens: BoardLens = .all

    @ObservationIgnored private let store: any BoardStore
    @ObservationIgnored let now: () -> Date
    @ObservationIgnored private let makeID: () -> UUID
    @ObservationIgnored let calendar: Calendar
    @ObservationIgnored private var loading: Task<Void, Never>?

    init(store: any BoardStore, now: @escaping () -> Date = Date.init, makeID: @escaping () -> UUID = UUID.init,
         calendar: Calendar = .current) {
        self.store = store
        self.now = now
        self.makeID = makeID
        self.calendar = calendar
    }

    var selectedBoard: Board? { boards.first { $0.id == selectedBoardID } }

    /// The selected board's columns, ordered.
    var columns: [BoardColumn] { columns(of: selectedBoardID) }

    /// The selected board's cards.
    var cards: [BoardCard] {
        let ids = Set(columns.map(\.id))
        return allCards.filter { ids.contains($0.columnID) }
    }

    // MARK: - Loading

    /// Concurrent callers share one load, so an empty store is seeded once.
    func load() async {
        if let loading {
            await loading.value
            return
        }
        let task = Task { await performLoad() }
        loading = task
        await task.value
        loading = nil
    }

    private func performLoad() async {
        do {
            var loadedBoards = try await store.boards()
            var loadedColumns = try await store.columns()
            if loadedBoards.isEmpty {
                let date = now()
                let board = Board(id: makeID(), title: "Personal", colorHex: nil, position: 0, createdAt: date, updatedAt: date)
                let seeded = defaultColumns(for: board.id)
                try await store.save(board)
                for column in seeded { try await store.save(column) }
                loadedBoards = [board]
                loadedColumns.append(contentsOf: seeded)
            }
            let loadedCards = try await store.cards()
            apply(boards: loadedBoards, columns: loadedColumns, cards: loadedCards)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoaded = true
    }

    func cards(in columnID: UUID) -> [BoardCard] {
        allCards.filter { $0.columnID == columnID }.sorted { $0.position < $1.position }
    }

    func isOverLimit(_ columnID: UUID) -> Bool {
        guard let limit = allColumns.first(where: { $0.id == columnID })?.wipLimit else { return false }
        return cards(in: columnID).count > limit
    }

    // MARK: - Cards

    func addCard(title: String, to columnID: UUID) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, allColumns.contains(where: { $0.id == columnID }) else { return }
        let date = now()
        let card = BoardCard(
            id: makeID(), columnID: columnID, title: trimmed, notes: "", priority: 0,
            dueDate: nil, labels: [], position: cards(in: columnID).count,
            createdAt: date, updatedAt: date
        )
        allCards.append(card)
        await persist { try await $0.save(card) }
    }

    /// Edits title, notes, priority, due date and labels. Column and position change only through `moveCard`.
    func updateCard(_ card: BoardCard) async {
        guard let index = allCards.firstIndex(where: { $0.id == card.id }) else { return }
        let trimmed = card.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var updated = card
        updated.title = trimmed
        updated.columnID = allCards[index].columnID
        updated.position = allCards[index].position
        updated.createdAt = allCards[index].createdAt
        updated.updatedAt = now()
        allCards[index] = updated
        await persist { try await $0.save(updated) }
    }

    func deleteCard(id: UUID) async {
        guard let card = allCards.first(where: { $0.id == id }) else { return }
        allCards.removeAll { $0.id == id }
        let changed = reindex(column: card.columnID)
        await persist { store in
            try await store.deleteCard(id: id)
            for item in changed { try await store.save(item) }
        }
    }

    func moveCard(id: UUID, to columnID: UUID, at index: Int) async {
        guard let card = allCards.first(where: { $0.id == id }),
              allColumns.contains(where: { $0.id == columnID }) else { return }
        let sourceID = card.columnID
        var target = cards(in: columnID).filter { $0.id != id }
        var moved = card
        moved.columnID = columnID
        target.insert(moved, at: min(max(index, 0), target.count))

        let date = now()
        var changed: [BoardCard] = []
        for (position, item) in target.enumerated() {
            var next = item
            next.position = position
            guard position != item.position || (item.id == id && sourceID != columnID) else { continue }
            next.updatedAt = date
            changed.append(next)
        }
        if sourceID != columnID {
            let rest = cards(in: sourceID).filter { $0.id != id }
            for (position, item) in rest.enumerated() where item.position != position {
                var next = item
                next.position = position
                next.updatedAt = date
                changed.append(next)
            }
        }
        guard !changed.isEmpty else { return }
        for item in changed {
            if let index = allCards.firstIndex(where: { $0.id == item.id }) { allCards[index] = item }
        }
        await persist { store in
            for item in changed { try await store.save(item) }
        }
    }

    // MARK: - Columns

    func addColumn(title: String) async {
        guard let boardID = selectedBoardID, let trimmed = cleaned(title) else { return }
        let date = now()
        let column = BoardColumn(
            id: makeID(), boardID: boardID, title: trimmed, colorHex: nil, position: columns.count,
            isDone: false, wipLimit: nil, createdAt: date, updatedAt: date
        )
        allColumns.append(column)
        await persist { try await $0.save(column) }
    }

    func renameColumn(id: UUID, title: String) async {
        guard let trimmed = cleaned(title) else { return }
        await mutateColumn(id) { $0.title = trimmed }
    }

    func setColumnColor(id: UUID, hex: String?) async {
        await mutateColumn(id) { $0.colorHex = hex }
    }

    func setColumnIsDone(id: UUID, _ isDone: Bool) async {
        await mutateColumn(id) { $0.isDone = isDone }
    }

    func setWIPLimit(id: UUID, _ limit: Int?) async {
        await mutateColumn(id) { $0.wipLimit = limit.map { max($0, 1) } }
    }

    func moveColumn(id: UUID, to index: Int) async {
        guard let column = allColumns.first(where: { $0.id == id }) else { return }
        var ordered = columns(of: column.boardID)
        guard let from = ordered.firstIndex(where: { $0.id == id }) else { return }
        let moving = ordered.remove(at: from)
        ordered.insert(moving, at: min(max(index, 0), ordered.count))
        let date = now()
        var changed: [BoardColumn] = []
        for (position, item) in ordered.enumerated() where item.position != position {
            ordered[position].position = position
            ordered[position].updatedAt = date
            changed.append(ordered[position])
        }
        for item in ordered {
            if let at = allColumns.firstIndex(where: { $0.id == item.id }) { allColumns[at] = item }
        }
        guard !changed.isEmpty else { return }
        await persist { store in
            for item in changed { try await store.save(item) }
        }
    }

    /// Deletes a column. With a `target` its cards move to the end of that column, otherwise they are deleted.
    /// The last remaining column of a board is never deleted.
    func deleteColumn(id: UUID, moveCardsTo target: UUID?) async {
        guard let column = allColumns.first(where: { $0.id == id }) else { return }
        let siblings = columns(of: column.boardID)
        guard siblings.count > 1 else { return }
        let destination = siblings.first { $0.id == target && $0.id != id }?.id
        let date = now()
        var moved: [BoardCard] = []
        if let destination {
            var position = cards(in: destination).count
            for var card in cards(in: id) {
                card.columnID = destination
                card.position = position
                card.updatedAt = date
                position += 1
                moved.append(card)
            }
            for card in moved {
                if let index = allCards.firstIndex(where: { $0.id == card.id }) { allCards[index] = card }
            }
        } else {
            allCards.removeAll { $0.columnID == id }
        }
        allColumns.removeAll { $0.id == id }
        var changedColumns: [BoardColumn] = []
        for (position, item) in columns(of: column.boardID).enumerated() where item.position != position {
            guard let index = allColumns.firstIndex(where: { $0.id == item.id }) else { continue }
            allColumns[index].position = position
            allColumns[index].updatedAt = date
            changedColumns.append(allColumns[index])
        }
        await persist { store in
            for card in moved { try await store.save(card) }
            try await store.deleteColumn(id: id)
            for changed in changedColumns { try await store.save(changed) }
        }
    }

    // MARK: - Boards

    func selectBoard(id: UUID) {
        guard boards.contains(where: { $0.id == id }) else { return }
        selectedBoardID = id
    }

    /// Creates a board with the default columns and selects it.
    func addBoard(title: String) async {
        guard let trimmed = cleaned(title) else { return }
        let date = now()
        let board = Board(
            id: makeID(), title: trimmed, colorHex: nil, position: boards.count, createdAt: date, updatedAt: date
        )
        let seeded = defaultColumns(for: board.id)
        boards.append(board)
        allColumns.append(contentsOf: seeded)
        selectedBoardID = board.id
        await persist { store in
            try await store.save(board)
            for column in seeded { try await store.save(column) }
        }
    }

    func renameBoard(id: UUID, title: String) async {
        guard let trimmed = cleaned(title) else { return }
        await mutateBoard(id) { $0.title = trimmed }
    }

    func setBoardColor(id: UUID, hex: String?) async {
        await mutateBoard(id) { $0.colorHex = hex }
    }

    func moveBoard(id: UUID, to index: Int) async {
        guard let from = boards.firstIndex(where: { $0.id == id }) else { return }
        var ordered = boards
        let board = ordered.remove(at: from)
        ordered.insert(board, at: min(max(index, 0), ordered.count))
        let date = now()
        var changed: [Board] = []
        for (position, item) in ordered.enumerated() where item.position != position {
            ordered[position].position = position
            ordered[position].updatedAt = date
            changed.append(ordered[position])
        }
        boards = ordered
        guard !changed.isEmpty else { return }
        await persist { store in
            for item in changed { try await store.save(item) }
        }
    }

    /// Deletes a board with its columns and cards. The last remaining board is never deleted.
    func deleteBoard(id: UUID) async {
        guard boards.count > 1, let index = boards.firstIndex(where: { $0.id == id }) else { return }
        let gone = Set(allColumns.filter { $0.boardID == id }.map(\.id))
        allCards.removeAll { gone.contains($0.columnID) }
        allColumns.removeAll { $0.boardID == id }
        boards.remove(at: index)
        if selectedBoardID == id { selectedBoardID = boards[min(index, boards.count - 1)].id }
        let date = now()
        var changed: [Board] = []
        for position in boards.indices where boards[position].position != position {
            boards[position].position = position
            boards[position].updatedAt = date
            changed.append(boards[position])
        }
        await persist { store in
            try await store.deleteBoard(id: id)
            for item in changed { try await store.save(item) }
        }
    }

    // MARK: - Helpers

    private func columns(of boardID: UUID?) -> [BoardColumn] {
        guard let boardID else { return [] }
        return allColumns.filter { $0.boardID == boardID }.sorted { $0.position < $1.position }
    }

    private func mutateBoard(_ id: UUID, _ change: (inout Board) -> Void) async {
        guard let index = boards.firstIndex(where: { $0.id == id }) else { return }
        change(&boards[index])
        boards[index].updatedAt = now()
        let board = boards[index]
        await persist { try await $0.save(board) }
    }

    private func defaultColumns(for boardID: UUID) -> [BoardColumn] {
        let date = now()
        return [("To Do", false), ("Doing", false), ("Done", true)].enumerated().map { position, entry in
            BoardColumn(
                id: makeID(), boardID: boardID, title: entry.0, colorHex: nil, position: position,
                isDone: entry.1, wipLimit: nil, createdAt: date, updatedAt: date
            )
        }
    }

    private func cleaned(_ title: String) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func apply(boards newBoards: [Board], columns newColumns: [BoardColumn], cards newCards: [BoardCard]) {
        boards = newBoards.sorted { $0.position < $1.position }
        allColumns = newColumns
        allCards = newCards
        if selectedBoardID == nil || !boards.contains(where: { $0.id == selectedBoardID }) {
            selectedBoardID = boards.first?.id
        }
    }

    private func mutateColumn(_ id: UUID, _ change: (inout BoardColumn) -> Void) async {
        guard let index = allColumns.firstIndex(where: { $0.id == id }) else { return }
        change(&allColumns[index])
        allColumns[index].updatedAt = now()
        let column = allColumns[index]
        await persist { try await $0.save(column) }
    }

    /// Rewrites the positions of a column's cards as 0...n-1 in their current order.
    /// Returns the cards whose position changed, already stamped with the new `updatedAt`.
    private func reindex(column columnID: UUID) -> [BoardCard] {
        let ordered = cards(in: columnID)
        var changedIDs = Set<UUID>()
        for (position, card) in ordered.enumerated() where card.position != position {
            if let index = allCards.firstIndex(where: { $0.id == card.id }) {
                allCards[index].position = position
                changedIDs.insert(card.id)
            }
        }
        stamp(ids: changedIDs, date: now())
        return allCards.filter { changedIDs.contains($0.id) }
    }

    private func stamp(ids: Set<UUID>, date: Date) {
        for index in allCards.indices where ids.contains(allCards[index].id) { allCards[index].updatedAt = date }
    }

    /// Runs the store work. On failure it records the message and re-syncs local state from the store.
    private func persist(_ work: (any BoardStore) async throws -> Void) async {
        do {
            try await work(store)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            if let storedBoards = try? await store.boards(), let storedColumns = try? await store.columns(),
               let storedCards = try? await store.cards() {
                apply(boards: storedBoards, columns: storedColumns, cards: storedCards)
            }
        }
    }
}
