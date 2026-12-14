// swiftlint:disable file_length type_body_length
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
    /// Every checklist item of every card.
    private(set) var allChecklistItems: [ChecklistItem] = []
    private(set) var isLoaded = false
    private(set) var errorMessage: String?
    /// Free-text filter (case and diacritic insensitive) over title, notes and labels.
    var query = ""
    var lens: BoardLens = .all
    /// Parent boards whose sub-boards are hidden in the panel. In memory only: everything starts expanded.
    var collapsedBoardIDs: Set<UUID> = []

    @ObservationIgnored private let store: any BoardStore
    @ObservationIgnored private let checklist: any ChecklistStore
    @ObservationIgnored private let activity: any CardActivityStore
    /// Nil when no assistant is wired (the editor then hides the rewrite button).
    @ObservationIgnored private let rewriter: CardRewriter?
    @ObservationIgnored let now: () -> Date
    @ObservationIgnored private let makeID: () -> UUID
    @ObservationIgnored let calendar: Calendar
    @ObservationIgnored private var loading: Task<Void, Never>?
    /// Called after cards or columns change (add, edit, delete, move, load). Lets the reminders re-plan.
    @ObservationIgnored var onCardsChanged: (() -> Void)?

    init(store: any BoardStore, checklist: (any ChecklistStore)? = nil, activity: (any CardActivityStore)? = nil, rewriter: CardRewriter? = nil,
         now: @escaping () -> Date = Date.init, makeID: @escaping () -> UUID = UUID.init,
         calendar: Calendar = .current) {
        self.store = store
        self.checklist = checklist ?? InMemoryChecklistStore()
        self.activity = activity ?? InMemoryCardActivityStore()
        self.rewriter = rewriter
        self.now = now
        self.makeID = makeID
        self.calendar = calendar
    }

    var canRewriteCards: Bool { rewriter != nil }

    /// Rewrites a card's title, notes and subtasks. The subtasks are saved here (checklist edits are not part of
    /// the editor's Save); the title and notes come back for the caller to put in its draft.
    func rewriteCard(id: UUID, title: String, notes: String) async throws -> CardRewrite {
        guard let rewriter else { throw CardRewriteError.unreadableReply }
        let current = checklist(for: id)
        let result = try await rewriter.rewrite(title: title, notes: notes, items: current.map(\.text))
        for (item, text) in zip(current, result.items) where item.text != text {
            await renameChecklistItem(id: item.id, text: text)
        }
        return result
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
            let loadedItems = try await checklist.checklistItems()
            apply(boards: loadedBoards, columns: loadedColumns, cards: loadedCards, items: loadedItems)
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
        onCardsChanged?()
        await persist { try await $0.save(card) }
        await log(event(.created, card: card, to: columnTitle(columnID), at: date))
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
        let before = allCards[index]
        allCards[index] = updated
        onCardsChanged?()
        await persist { try await $0.save(updated) }
        await log(changes(from: before, to: updated, at: updated.updatedAt))
    }

    func deleteCard(id: UUID) async {
        guard let card = allCards.first(where: { $0.id == id }) else { return }
        allCards.removeAll { $0.id == id }
        onCardsChanged?()
        allChecklistItems.removeAll { $0.cardID == id }
        let changed = reindex(column: card.columnID)
        let checklist = checklist
        await persist { store in
            try await checklist.deleteChecklistItems(cardID: id)
            try await store.deleteCard(id: id)
            for item in changed { try await store.save(item) }
        }
        await log(event(.deleted, card: card, from: columnTitle(card.columnID), at: now()))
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
        onCardsChanged?()
        await persist { store in
            for item in changed { try await store.save(item) }
        }
        if sourceID != columnID {
            await log(event(.moved, card: card, from: columnTitle(sourceID), to: columnTitle(columnID), at: date,
                            toIsDone: isDoneColumn(columnID)))
        }
    }

    // MARK: - Activity

    /// The newest events of a card, newest first. Empty if the trail cannot be read.
    func history(of cardID: UUID, limit: Int = 8) async -> [CardActivity] {
        (try? await activity.activity(cardID: cardID, limit: limit)) ?? []
    }

    /// Best effort: the trail never blocks or fails an edit.
    private func log(_ events: [CardActivity]) async {
        guard !events.isEmpty else { return }
        try? await activity.record(events)
    }

    private func log(_ event: CardActivity) async { await log([event]) }

    private func columnTitle(_ id: UUID) -> String { allColumns.first { $0.id == id }?.title ?? "?" }

    private func isDoneColumn(_ id: UUID) -> Bool { allColumns.first { $0.id == id }?.isDone ?? false }

    private func event(_ kind: CardActivity.Kind, card: BoardCard, from: String? = nil, to: String? = nil,
                       at date: Date, toIsDone: Bool = false) -> CardActivity {
        CardActivity(id: makeID(), cardID: card.id, boardID: allColumns.first { $0.id == card.columnID }?.boardID,
                     kind: kind, from: from, to: to, toIsDone: toIsDone, at: date)
    }

    private static let priorityNames = ["none", "low", "medium", "high"]

    /// One event per field that actually changed.
    private func changes(from old: BoardCard, to new: BoardCard, at date: Date) -> [CardActivity] {
        func priority(_ value: Int) -> String { Self.priorityNames[min(max(value, 0), 3)] }
        func due(_ value: Date?) -> String? { value?.formatted(date: .abbreviated, time: .omitted) }
        var events: [CardActivity] = []
        if old.title != new.title { events.append(event(.title, card: new, from: old.title, to: new.title, at: date)) }
        if old.notes != new.notes { events.append(event(.notes, card: new, at: date)) }
        if old.priority != new.priority {
            events.append(event(.priority, card: new, from: priority(old.priority), to: priority(new.priority), at: date))
        }
        if old.dueDate != new.dueDate { events.append(event(.dueDate, card: new, from: due(old.dueDate), to: due(new.dueDate), at: date)) }
        if old.labels != new.labels {
            events.append(event(.labels, card: new, from: old.labels.joined(separator: ", "), to: new.labels.joined(separator: ", "), at: date))
        }
        return events
    }

    // MARK: - Checklist

    /// The card's items in order.
    func checklist(for cardID: UUID) -> [ChecklistItem] {
        allChecklistItems.filter { $0.cardID == cardID }.sorted { $0.position < $1.position }
    }

    /// The first item still to do, in order: what the card shows so it can be ticked without opening it.
    func nextChecklistItem(of cardID: UUID) -> ChecklistItem? {
        checklist(for: cardID).first { !$0.isDone }
    }

    /// Done items over total items, or nil when the card has no checklist.
    func progress(of cardID: UUID) -> Double? {
        let items = allChecklistItems.filter { $0.cardID == cardID }
        guard !items.isEmpty else { return nil }
        return Double(items.filter(\.isDone).count) / Double(items.count)
    }

    func addChecklistItem(text: String, to cardID: UUID) async {
        guard let trimmed = cleaned(text), allCards.contains(where: { $0.id == cardID }) else { return }
        let date = now()
        let item = ChecklistItem(
            id: makeID(), cardID: cardID, text: trimmed, isDone: false, position: checklist(for: cardID).count,
            createdAt: date, updatedAt: date
        )
        allChecklistItems.append(item)
        await persistChecklist { try await $0.save(item) }
        if let card = allCards.first(where: { $0.id == cardID }) { await log(event(.checklistAdded, card: card, to: trimmed, at: date)) }
    }

    func toggleChecklistItem(id: UUID) async {
        await mutateChecklistItem(id) { $0.isDone.toggle() }
        if let item = allChecklistItems.first(where: { $0.id == id }), let card = allCards.first(where: { $0.id == item.cardID }) {
            await log(event(item.isDone ? .checklistDone : .checklistReopened, card: card, to: item.text, at: now()))
            if item.isDone { await advanceCard(card.id) }
        }
    }

    /// Checklist-driven flow: when every item is done the card goes to the board's done column; when the
    /// first item is ticked and the card still sits in the first column it goes to the next one.
    private func advanceCard(_ cardID: UUID) async {
        guard let card = allCards.first(where: { $0.id == cardID }),
              let current = allColumns.first(where: { $0.id == card.columnID }) else { return }
        let ordered = allColumns.filter { $0.boardID == current.boardID }.sorted { $0.position < $1.position }
        let items = checklist(for: cardID)
        let finished = !items.isEmpty && items.allSatisfy(\.isDone)
        let target: BoardColumn?
        if finished {
            guard !current.isDone else { return }
            target = ordered.first(where: \.isDone)
        } else if ordered.first?.id == current.id, !current.isDone,
                  let next = ordered.dropFirst().first, !next.isDone {
            target = next
        } else {
            target = nil
        }
        guard let target else { return }
        await moveCard(id: cardID, to: target.id, at: cards(in: target.id).count)
    }

    func renameChecklistItem(id: UUID, text: String) async {
        guard let trimmed = cleaned(text) else { return }
        await mutateChecklistItem(id) { $0.text = trimmed }
    }

    func deleteChecklistItem(id: UUID) async {
        guard let item = allChecklistItems.first(where: { $0.id == id }) else { return }
        allChecklistItems.removeAll { $0.id == id }
        let changed = reindexChecklist(of: item.cardID)
        await persistChecklist { store in
            try await store.deleteChecklistItem(id: id)
            for changedItem in changed { try await store.save(changedItem) }
        }
        if let card = allCards.first(where: { $0.id == item.cardID }) { await log(event(.checklistRemoved, card: card, from: item.text, at: now())) }
    }

    func moveChecklistItem(id: UUID, to index: Int) async {
        guard let item = allChecklistItems.first(where: { $0.id == id }) else { return }
        var ordered = checklist(for: item.cardID)
        guard let from = ordered.firstIndex(where: { $0.id == id }) else { return }
        let moving = ordered.remove(at: from)
        ordered.insert(moving, at: min(max(index, 0), ordered.count))
        let date = now()
        var changed: [ChecklistItem] = []
        for position in ordered.indices where ordered[position].position != position {
            ordered[position].position = position
            ordered[position].updatedAt = date
            changed.append(ordered[position])
        }
        guard !changed.isEmpty else { return }
        for entry in changed {
            if let at = allChecklistItems.firstIndex(where: { $0.id == entry.id }) { allChecklistItems[at] = entry }
        }
        await persistChecklist { store in
            for entry in changed { try await store.save(entry) }
        }
    }

    private func mutateChecklistItem(_ id: UUID, _ change: (inout ChecklistItem) -> Void) async {
        guard let index = allChecklistItems.firstIndex(where: { $0.id == id }) else { return }
        change(&allChecklistItems[index])
        allChecklistItems[index].updatedAt = now()
        let item = allChecklistItems[index]
        await persistChecklist { try await $0.save(item) }
    }

    /// Rewrites the positions of a card's items as 0...n-1. Returns the items that changed, already stamped.
    private func reindexChecklist(of cardID: UUID) -> [ChecklistItem] {
        let date = now()
        var changed: [ChecklistItem] = []
        for (position, item) in checklist(for: cardID).enumerated() where item.position != position {
            guard let index = allChecklistItems.firstIndex(where: { $0.id == item.id }) else { continue }
            allChecklistItems[index].position = position
            allChecklistItems[index].updatedAt = date
            changed.append(allChecklistItems[index])
        }
        return changed
    }

    /// Like `persist`, for the checklist port. On failure the whole state is re-read from the stores.
    private func persistChecklist(_ work: (any ChecklistStore) async throws -> Void) async {
        let checklist = checklist
        await persist { _ in try await work(checklist) }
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
        var removedCardIDs: Set<UUID> = []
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
            let doomedCards = Set(cards(in: id).map(\.id))
            allChecklistItems.removeAll { doomedCards.contains($0.cardID) }
            removedCardIDs = doomedCards
            allCards.removeAll { $0.columnID == id }
        }
        allColumns.removeAll { $0.id == id }
        onCardsChanged?()
        var changedColumns: [BoardColumn] = []
        for (position, item) in columns(of: column.boardID).enumerated() where item.position != position {
            guard let index = allColumns.firstIndex(where: { $0.id == item.id }) else { continue }
            allColumns[index].position = position
            allColumns[index].updatedAt = date
            changedColumns.append(allColumns[index])
        }
        let checklist = checklist
        await persist { store in
            for card in moved { try await store.save(card) }
            for cardID in removedCardIDs { try await checklist.deleteChecklistItems(cardID: cardID) }
            try await store.deleteColumn(id: id)
            for changed in changedColumns { try await store.save(changed) }
        }
        if let destination {
            await log(moved.map { event(.moved, card: $0, from: column.title, to: columnTitle(destination), at: date,
                                        toIsDone: isDoneColumn(destination)) })
        }
    }

    // MARK: - Boards

    func selectBoard(id: UUID) {
        guard boards.contains(where: { $0.id == id }) else { return }
        selectedBoardID = id
    }

    /// Boards nest up to this many levels (`IDBi` > `id-backend` > `api` is 3).
    static let maxBoardDepth = 3

    /// Creates a board with the default columns and selects it. With a `parent` it becomes the last sub-board of that
    /// board; an unknown parent or one that is already at the deepest level creates nothing.
    func addBoard(title: String, parent: UUID? = nil) async {
        guard let trimmed = cleaned(title), canAddBoard(under: parent) else { return }
        let date = now()
        let board = Board(
            id: makeID(), title: trimmed, colorHex: nil, position: children(of: parent).count, parentID: parent,
            createdAt: date, updatedAt: date
        )
        let seeded = defaultColumns(for: board.id)
        boards.append(board)
        allColumns.append(contentsOf: seeded)
        sortBoardsAsTree()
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

    /// Moves a board to `index` among its siblings (the boards with the same parent).
    func moveBoard(id: UUID, to index: Int) async {
        guard let board = boards.first(where: { $0.id == id }) else { return }
        var ordered = children(of: board.parentID)
        guard let from = ordered.firstIndex(where: { $0.id == id }) else { return }
        let moving = ordered.remove(at: from)
        ordered.insert(moving, at: min(max(index, 0), ordered.count))
        let changed = renumber(ordered)
        sortBoardsAsTree()
        guard !changed.isEmpty else { return }
        await persist { store in
            for item in changed { try await store.save(item) }
        }
    }

    /// Nests a board under `parent` (`nil` makes it top-level), as the last sibling or at `index`.
    /// Refused (no change) when the parent is the board itself or one of its descendants, or when the tree would get
    /// deeper than `maxBoardDepth`.
    func setParent(id: UUID, to parent: UUID?, at index: Int? = nil) async {
        guard let board = boards.first(where: { $0.id == id }), canSetParent(id: id, to: parent) else { return }
        let oldParent = board.parentID
        let date = now()
        var changed: [Board] = []
        if oldParent != parent {
            guard let at = boards.firstIndex(where: { $0.id == id }) else { return }
            boards[at].parentID = parent
            boards[at].updatedAt = date
        }
        var target = children(of: parent).filter { $0.id != id }
        guard let moved = boards.first(where: { $0.id == id }) else { return }
        target.insert(moved, at: min(max(index ?? target.count, 0), target.count))
        changed += renumber(target, forced: oldParent != parent ? [id] : [])
        if oldParent != parent { changed += renumber(children(of: oldParent)) }
        sortBoardsAsTree()
        guard !changed.isEmpty else { return }
        await persist { store in
            for item in changed { try await store.save(item) }
        }
    }

    /// Deletes a board with its sub-boards, their columns and cards. At least one board always remains.
    func deleteBoard(id: UUID) async {
        guard let board = boards.first(where: { $0.id == id }) else { return }
        let doomed = [board.id] + descendants(of: id).map(\.id)
        guard boards.count > doomed.count, let index = boards.firstIndex(where: { $0.id == id }) else { return }
        let gone = Set(allColumns.filter { doomed.contains($0.boardID) }.map(\.id))
        let goneCards = Set(allCards.filter { gone.contains($0.columnID) }.map(\.id))
        allChecklistItems.removeAll { goneCards.contains($0.cardID) }
        allCards.removeAll { gone.contains($0.columnID) }
        allColumns.removeAll { doomed.contains($0.boardID) }
        onCardsChanged?()
        boards.removeAll { doomed.contains($0.id) }
        if let selected = selectedBoardID, doomed.contains(selected) {
            if let parent = board.parentID, boards.contains(where: { $0.id == parent }) {
                selectedBoardID = parent
            } else {
                selectedBoardID = boards[min(index, boards.count - 1)].id
            }
        }
        let changed = renumber(children(of: board.parentID))
        sortBoardsAsTree()
        let checklist = checklist
        await persist { store in
            for cardID in goneCards { try await checklist.deleteChecklistItems(cardID: cardID) }
            for gone in doomed.reversed() { try await store.deleteBoard(id: gone) }
            for item in changed { try await store.save(item) }
        }
    }

    // MARK: - Board tree

    /// Boards without a parent (or whose parent no longer exists), in order.
    var rootBoards: [Board] { children(of: nil) }

    /// The sub-boards of `parent` (`nil` for the top level), ordered by `position`.
    func children(of parent: UUID?) -> [Board] {
        let ids = Set(boards.map(\.id))
        return boards.filter { item in
            if let parentID = item.parentID, parentID != item.id, ids.contains(parentID) { return parentID == parent }
            return parent == nil
        }
        .sorted { ($0.position, $0.createdAt) < ($1.position, $1.createdAt) }
    }

    /// Every board below `id`, parents before children.
    func descendants(of id: UUID) -> [Board] {
        var result: [Board] = []
        var seen: Set<UUID> = [id]
        var queue = children(of: id)
        while !queue.isEmpty {
            let next = queue.removeFirst()
            guard seen.insert(next.id).inserted else { continue }
            result.append(next)
            queue.append(contentsOf: children(of: next.id))
        }
        return result
    }

    /// The boards from the top level down to `id`, inclusive.
    func ancestry(of id: UUID) -> [Board] {
        var chain: [Board] = []
        var current = boards.first { $0.id == id }
        while let item = current, !chain.contains(where: { $0.id == item.id }) {
            chain.insert(item, at: 0)
            current = item.parentID.flatMap { parent in boards.first { $0.id == parent } }
        }
        return chain
    }

    /// 1 for a top-level board, 2 for its sub-boards, and so on.
    func depth(of id: UUID) -> Int { ancestry(of: id).count }

    /// `IDBi › id-backend`: the titles from the top level down to the board.
    func path(of id: UUID) -> String { ancestry(of: id).map(\.title).joined(separator: " › ") }

    /// Number of boards, columns and cards that deleting `id` removes (the board and everything below it).
    func deletionImpact(of id: UUID) -> (boards: Int, columns: Int, cards: Int) {
        let ids = [id] + descendants(of: id).map(\.id)
        let columnIDs = Set(allColumns.filter { ids.contains($0.boardID) }.map(\.id))
        return (ids.count, columnIDs.count, allCards.filter { columnIDs.contains($0.columnID) }.count)
    }

    /// Levels of the subtree rooted at `id` (1 for a board without sub-boards).
    private func height(of id: UUID) -> Int {
        1 + (descendants(of: id).map { depth(of: $0.id) }.max().map { $0 - depth(of: id) } ?? 0)
    }

    /// Whether a new board fits under `parent` (`nil` is always fine).
    func canAddBoard(under parent: UUID?) -> Bool {
        guard let parent else { return true }
        return boards.contains { $0.id == parent } && depth(of: parent) < Self.maxBoardDepth
    }

    /// Whether `setParent` would accept the change: no cycles, parent exists, depth within `maxBoardDepth`.
    func canSetParent(id: UUID, to parent: UUID?) -> Bool {
        guard boards.contains(where: { $0.id == id }) else { return false }
        guard let parent else { return true }
        guard parent != id, boards.contains(where: { $0.id == parent }),
              !descendants(of: id).contains(where: { $0.id == parent }) else { return false }
        return depth(of: parent) + height(of: id) <= Self.maxBoardDepth
    }

    /// Rewrites `position` as 0...n-1 for the ordered siblings in `boards`. Returns the boards that changed
    /// (stamped), always including the `forced` ones.
    private func renumber(_ ordered: [Board], forced: Set<UUID> = []) -> [Board] {
        let date = now()
        var changed: [Board] = []
        for (position, item) in ordered.enumerated() {
            guard let at = boards.firstIndex(where: { $0.id == item.id }) else { continue }
            guard boards[at].position != position || forced.contains(item.id) else { continue }
            boards[at].position = position
            boards[at].updatedAt = date
            changed.append(boards[at])
        }
        return changed
    }

    /// Keeps `boards` in tree order: top-level boards by position, each followed by its sub-boards.
    private func sortBoardsAsTree() {
        var ordered: [Board] = []
        var seen = Set<UUID>()
        func visit(_ item: Board) {
            guard seen.insert(item.id).inserted else { return }
            ordered.append(item)
            for child in children(of: item.id) { visit(child) }
        }
        for root in rootBoards { visit(root) }
        for item in boards where !seen.contains(item.id) { visit(item) }
        boards = ordered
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

    private func apply(boards newBoards: [Board], columns newColumns: [BoardColumn], cards newCards: [BoardCard],
                       items newItems: [ChecklistItem]) {
        allChecklistItems = newItems
        boards = newBoards.sorted { $0.position < $1.position }
        sortBoardsAsTree()
        allColumns = newColumns
        allCards = newCards
        onCardsChanged?()
        if selectedBoardID == nil || !boards.contains(where: { $0.id == selectedBoardID }) {
            selectedBoardID = boards.first?.id
        }
    }

    private func mutateColumn(_ id: UUID, _ change: (inout BoardColumn) -> Void) async {
        guard let index = allColumns.firstIndex(where: { $0.id == id }) else { return }
        change(&allColumns[index])
        allColumns[index].updatedAt = now()
        onCardsChanged?()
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
               let storedCards = try? await store.cards(), let storedItems = try? await checklist.checklistItems() {
                apply(boards: storedBoards, columns: storedColumns, cards: storedCards, items: storedItems)
            }
        }
    }
}

// swiftlint:enable file_length type_body_length
