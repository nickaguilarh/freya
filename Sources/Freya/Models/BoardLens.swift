import Foundation

/// A saved view over the cards of every board (the panel's "Views").
enum BoardLens: String, CaseIterable, Identifiable {
    case all, today, thisWeek, overdue

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .today: "Today"
        case .thisWeek: "This week"
        case .overdue: "Overdue"
        }
    }

    /// Lowercased and stripped of diacritics, for case- and diacritic-insensitive matching.
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}

extension BoardSession {
    // MARK: - Progress and counts

    /// Share of the board's cards that sit in a done column, 0...1. 0 when the board has no cards.
    func progress(for boardID: UUID) -> Double {
        let ids = Set(allColumns.filter { $0.boardID == boardID }.map(\.id))
        let doneIDs = Set(allColumns.filter { $0.boardID == boardID && $0.isDone }.map(\.id))
        let boardCards = allCards.filter { ids.contains($0.columnID) }
        guard !boardCards.isEmpty else { return 0 }
        return Double(boardCards.filter { doneIDs.contains($0.columnID) }.count) / Double(boardCards.count)
    }

    func cardCount(in boardID: UUID) -> Int {
        let ids = Set(allColumns.filter { $0.boardID == boardID }.map(\.id))
        return allCards.reduce(0) { $0 + (ids.contains($1.columnID) ? 1 : 0) }
    }

    // MARK: - Filtering

    var isFiltering: Bool {
        lens != .all || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// `cards(in:)` with the lens and the query applied.
    func visibleCards(in columnID: UUID) -> [BoardCard] {
        let matcher = makeMatcher(lens: lens)
        return cards(in: columnID).filter(matcher)
    }

    func visibleCount(in columnID: UUID) -> Int { visibleCards(in: columnID).count }
    func totalCount(in columnID: UUID) -> Int { cards(in: columnID).count }

    /// Selected board only: cards that match / all cards.
    var visibleTotal: Int { selectedBoardID.map { matchCount(forBoard: $0) } ?? 0 }
    var total: Int { selectedBoardID.map { cardCount(in: $0) } ?? 0 }

    /// Cards of the board that match the lens and the query (all of them when not filtering).
    func matchCount(forBoard boardID: UUID) -> Int {
        matchCount(forBoard: boardID, matcher: makeMatcher(lens: lens))
    }

    /// All boards (in tree order) when not filtering, otherwise those with a match; the selected board is always kept,
    /// and so are the ancestors of any kept board so the tree stays connected.
    var visibleBoards: [Board] {
        guard isFiltering else { return boards }
        let matcher = makeMatcher(lens: lens)
        var keep = Set<UUID>()
        for item in boards where item.id == selectedBoardID || matchCount(forBoard: item.id, matcher: matcher) > 0 {
            keep.formUnion(ancestry(of: item.id).map(\.id))
        }
        return boards.filter { keep.contains($0.id) }
    }

    /// Cards matching `lens` and the current query across all boards (for the panel's view counters).
    func lensCount(_ lens: BoardLens) -> Int {
        allCards.filter(makeMatcher(lens: lens)).count
    }

    fileprivate func matchCount(forBoard boardID: UUID, matcher: (BoardCard) -> Bool) -> Int {
        let ids = Set(allColumns.filter { $0.boardID == boardID }.map(\.id))
        return allCards.reduce(0) { $0 + (ids.contains($1.columnID) && matcher($1) ? 1 : 0) }
    }

    /// Builds a predicate for `lens` plus the current query. Done columns and dates are resolved once.
    fileprivate func makeMatcher(lens: BoardLens) -> (BoardCard) -> Bool {
        let needle = BoardLens.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        let doneIDs = Set(allColumns.filter(\.isDone).map(\.id))
        let current = now()
        let startOfToday = calendar.startOfDay(for: current)
        let week = calendar.dateInterval(of: .weekOfYear, for: current)
        return { card in
            if !needle.isEmpty {
                let haystack = ([card.title, card.notes] + card.labels).map(BoardLens.fold)
                guard haystack.contains(where: { $0.contains(needle) }) else { return false }
            }
            switch lens {
            case .all:
                return true
            case .today:
                guard let due = card.dueDate, !doneIDs.contains(card.columnID) else { return false }
                return self.calendar.isDate(due, inSameDayAs: current)
            case .thisWeek:
                guard let due = card.dueDate, !doneIDs.contains(card.columnID), let week else { return false }
                return due >= week.start && due < week.end
            case .overdue:
                guard let due = card.dueDate, !doneIDs.contains(card.columnID) else { return false }
                return due < startOfToday
            }
        }
    }
}
