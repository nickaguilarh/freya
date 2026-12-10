// swiftlint:disable file_length line_length type_body_length
import Foundation

/// The board tools of the AI and of the MCP server. Everything goes through `BoardSession`'s use
/// cases, so the open window updates by itself and the store rules (trimming, reindexing, the last
/// column/board is never deleted) apply the same way as in the UI.
@MainActor
final class BoardToolbox: AIToolProvider {
    static let prefix = "board_"
    let id = "board"
    let title = "Board"
    static let searchLimit = 50
    static let cardLimit = 200
    static let exportLimit = 60_000
    static let maxPriority = 3

    let tools: [AIToolSpec]
    private let board: BoardSession

    init(board: BoardSession) {
        self.board = board
        self.tools = Self.specs()
    }

    func call(name: String, argumentsJSON: String) async -> AIToolResult {
        let shortName = name.hasPrefix(Self.prefix) ? String(name.dropFirst(Self.prefix.count)) : name
        guard name.hasPrefix(Self.prefix), tools.contains(where: { $0.name == name }) else {
            let names = tools.map(\.name).joined(separator: ", ")
            return .failure("Unknown tool '\(name)'. Available tools: \(names).")
        }
        do {
            let args = try Args(json: argumentsJSON)
            await board.load()
            let result = try await run(shortName, args)
            if let message = board.errorMessage {
                return .failure("The board could not be saved: \(message)")
            }
            return .ok(try Self.encode(result))
        } catch let error as ToolError {
            return .failure(error.message)
        } catch {
            return .failure("Unexpected error: \(error.localizedDescription)")
        }
    }

    // MARK: - Dispatch

    private func run(_ name: String, _ args: Args) async throws -> [String: Any] {
        switch name {
        case "list_boards": return listBoards()
        case "get_board": return try getBoard(args)
        case "search_cards": return try searchCards(args)
        case "create_card": return try await createCard(args)
        case "update_card": return try await updateCard(args)
        case "move_card": return try await moveCard(args)
        case "delete_card": return try await deleteCard(args)
        case "create_column": return try await createColumn(args)
        case "rename_column": return try await renameColumn(args)
        case "delete_column": return try await deleteColumn(args)
        case "create_board": return try await createBoard(args)
        case "set_parent": return try await setParent(args)
        case "rename_board": return try await renameBoard(args)
        case "delete_board": return try await deleteBoard(args)
        default: return try await runChecklist(name, args)
        }
    }

    private func runChecklist(_ name: String, _ args: Args) async throws -> [String: Any] {
        switch name {
        case "add_checklist_item": return try await addChecklistItem(args)
        case "toggle_checklist_item": return try await toggleChecklistItem(args)
        case "delete_checklist_item": return try await deleteChecklistItem(args)
        case "export_markdown": return try exportMarkdown(args)
        default: throw ToolError("Unknown tool '\(name)'.")
        }
    }

    // MARK: - Reading

    private func listBoards() -> [String: Any] {
        let items: [[String: Any]] = board.boards.map { item in
            let columnIDs = Set(board.allColumns.filter { $0.boardID == item.id }.map(\.id))
            return [
                "id": item.id.uuidString,
                "title": item.title,
                "parent_id": item.parentID.map { $0.uuidString as Any } ?? NSNull(),
                "path": board.path(of: item.id),
                "depth": board.depth(of: item.id),
                "selected": item.id == board.selectedBoardID,
                "columns": columnIDs.count,
                "cards": board.allCards.filter { columnIDs.contains($0.columnID) }.count
            ]
        }
        return ["boards": items]
    }

    private func getBoard(_ args: Args) throws -> [String: Any] {
        let target = try resolveBoard(args.optionalUUID("board_id"))
        var remaining = Self.cardLimit
        var truncated = false
        var columns: [[String: Any]] = []
        for column in orderedColumns(of: target.id) {
            let all = board.cards(in: column.id)
            let shown = Array(all.prefix(remaining))
            remaining -= shown.count
            if shown.count < all.count { truncated = true }
            var entry = columnJSON(column)
            entry["card_count"] = all.count
            entry["cards"] = shown.map(cardJSON)
            columns.append(entry)
        }
        var result: [String: Any] = ["id": target.id.uuidString, "title": target.title, "columns": columns]
        if truncated { result["note"] = "Truncated to the first \(Self.cardLimit) cards. Use board_search_cards to find others." }
        return result
    }

    private func searchCards(_ args: Args) throws -> [String: Any] {
        let query = try args.string("query")
        let boardID = try args.optionalUUID("board_id")
        if let boardID { _ = try resolveBoard(boardID) }
        let columns = board.allColumns.filter { boardID == nil || $0.boardID == boardID }
        let titles = Dictionary(uniqueKeysWithValues: columns.map { ($0.id, $0.title) })
        let matches = board.allCards.filter { card in
            titles[card.columnID] != nil && (query.isEmpty || Self.matches(card, query))
        }.sorted { ($0.columnID.uuidString, $0.position) < ($1.columnID.uuidString, $1.position) }
        let shown = matches.prefix(Self.searchLimit).map { card -> [String: Any] in
            var entry = cardJSON(card)
            entry["column_title"] = titles[card.columnID] ?? ""
            return entry
        }
        var result: [String: Any] = ["total": matches.count, "cards": shown]
        if matches.count > Self.searchLimit {
            result["note"] = "Showing the first \(Self.searchLimit) of \(matches.count). Narrow the query."
        }
        return result
    }

    private static func matches(_ card: BoardCard, _ query: String) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let haystack = ([card.title, card.notes] + card.labels).joined(separator: "\n")
        return query.split(separator: " ").allSatisfy { haystack.range(of: String($0), options: options) != nil }
    }

    // MARK: - Cards

    private func createCard(_ args: Args) async throws -> [String: Any] {
        let columnID = try args.uuid("column_id")
        _ = try column(columnID)
        let title = try args.string("title", trimmed: true, nonEmpty: true)
        let notes = try args.optionalString("notes")
        let priority = try args.optionalPriority()
        let due = try args.optionalDate("due_date")
        let labels = try args.optionalLabels()

        let before = Set(board.allCards.map(\.id))
        await board.addCard(title: title, to: columnID)
        guard var card = board.allCards.first(where: { !before.contains($0.id) }) else {
            throw ToolError("The card could not be created.")
        }
        if notes != nil || priority != nil || due != nil || labels != nil {
            if let notes { card.notes = notes }
            if let priority { card.priority = priority }
            if let due { card.dueDate = due.value }
            if let labels { card.labels = labels }
            await board.updateCard(card)
        }
        guard let created = board.allCards.first(where: { $0.id == card.id }) else {
            throw ToolError("The card could not be created.")
        }
        return ["created": cardJSON(created)]
    }

    private func updateCard(_ args: Args) async throws -> [String: Any] {
        var card = try self.card(try args.uuid("card_id"))
        var changed = false
        if args.has("title") {
            card.title = try args.string("title", trimmed: true, nonEmpty: true)
            changed = true
        }
        if let notes = try args.optionalString("notes") { card.notes = notes; changed = true }
        if let priority = try args.optionalPriority() { card.priority = priority; changed = true }
        if let due = try args.optionalDate("due_date") { card.dueDate = due.value; changed = true }
        if let labels = try args.optionalLabels() { card.labels = labels; changed = true }
        guard changed else {
            throw ToolError("Nothing to update. Pass at least one of: title, notes, priority, due_date, labels.")
        }
        await board.updateCard(card)
        guard let updated = board.allCards.first(where: { $0.id == card.id }) else {
            throw ToolError("The card no longer exists.")
        }
        return ["updated": cardJSON(updated)]
    }

    private func moveCard(_ args: Args) async throws -> [String: Any] {
        let card = try self.card(try args.uuid("card_id"))
        let target = try column(try args.uuid("column_id"))
        let count = board.cards(in: target.id).filter { $0.id != card.id }.count
        var position = count
        if let requested = try args.optionalInt("position") {
            guard requested >= 0 else { throw ToolError("'position' must be 0 or greater (0 is the top).") }
            position = min(requested, count)
        }
        await board.moveCard(id: card.id, to: target.id, at: position)
        guard let moved = board.allCards.first(where: { $0.id == card.id }) else {
            throw ToolError("The card no longer exists.")
        }
        return ["moved": cardJSON(moved), "column_title": target.title]
    }

    private func deleteCard(_ args: Args) async throws -> [String: Any] {
        let card = try self.card(try args.uuid("card_id"))
        await board.deleteCard(id: card.id)
        guard !board.allCards.contains(where: { $0.id == card.id }) else {
            throw ToolError("The card could not be deleted.")
        }
        return ["deleted_card": ["id": card.id.uuidString, "title": card.title]]
    }

    // MARK: - Checklist

    private func addChecklistItem(_ args: Args) async throws -> [String: Any] {
        let card = try self.card(try args.uuid("card_id"))
        let text = try args.string("text", trimmed: true, nonEmpty: true)
        let before = Set(board.allChecklistItems.map(\.id))
        await board.addChecklistItem(text: text, to: card.id)
        guard let item = board.allChecklistItems.first(where: { !before.contains($0.id) }) else {
            throw ToolError("The checklist item could not be added.")
        }
        return ["added": itemJSON(item), "card_id": card.id.uuidString, "progress": progressJSON(card.id)]
    }

    private func toggleChecklistItem(_ args: Args) async throws -> [String: Any] {
        let item = try checklistItem(try args.uuid("item_id"))
        let done = try args.optionalBool("done")
        if done == nil || done != item.isDone { await board.toggleChecklistItem(id: item.id) }
        guard let updated = board.allChecklistItems.first(where: { $0.id == item.id }) else {
            throw ToolError("The checklist item no longer exists.")
        }
        return ["updated": itemJSON(updated), "card_id": updated.cardID.uuidString, "progress": progressJSON(updated.cardID)]
    }

    private func deleteChecklistItem(_ args: Args) async throws -> [String: Any] {
        let item = try checklistItem(try args.uuid("item_id"))
        await board.deleteChecklistItem(id: item.id)
        guard !board.allChecklistItems.contains(where: { $0.id == item.id }) else {
            throw ToolError("The checklist item could not be deleted.")
        }
        return ["deleted_item": ["id": item.id.uuidString, "text": item.text], "card_id": item.cardID.uuidString,
                "progress": progressJSON(item.cardID)]
    }

    // MARK: - Columns

    private func createColumn(_ args: Args) async throws -> [String: Any] {
        let title = try args.string("title", trimmed: true, nonEmpty: true)
        let target = try resolveBoard(args.optionalUUID("board_id"))
        let previous = board.selectedBoardID
        let before = Set(board.allColumns.map(\.id))
        board.selectBoard(id: target.id)
        await board.addColumn(title: title)
        if let previous { board.selectBoard(id: previous) }
        guard let created = board.allColumns.first(where: { !before.contains($0.id) }) else {
            throw ToolError("The column could not be created.")
        }
        return ["created": columnJSON(created), "board_id": target.id.uuidString]
    }

    private func renameColumn(_ args: Args) async throws -> [String: Any] {
        let existing = try column(try args.uuid("column_id"))
        let title = try args.string("title", trimmed: true, nonEmpty: true)
        await board.renameColumn(id: existing.id, title: title)
        return ["renamed": ["id": existing.id.uuidString, "from": existing.title, "to": title]]
    }

    private func deleteColumn(_ args: Args) async throws -> [String: Any] {
        let existing = try column(try args.uuid("column_id"))
        let destination = try args.optionalUUID("move_cards_to")
        var destinationTitle: String?
        if let destination {
            let target = try column(destination)
            guard target.id != existing.id, target.boardID == existing.boardID else {
                throw ToolError("'move_cards_to' must be a different column of the same board.")
            }
            destinationTitle = target.title
        }
        let cardCount = board.cards(in: existing.id).count
        await board.deleteColumn(id: existing.id, moveCardsTo: destination)
        guard !board.allColumns.contains(where: { $0.id == existing.id }) else {
            throw ToolError("A board must keep at least one column, so '\(existing.title)' was not deleted.")
        }
        var result: [String: Any] = ["deleted_column": ["id": existing.id.uuidString, "title": existing.title]]
        if let destinationTitle {
            result["cards_moved"] = cardCount
            result["cards_moved_to"] = destinationTitle
        } else {
            result["cards_deleted"] = cardCount
        }
        return result
    }

    // MARK: - Boards

    private func createBoard(_ args: Args) async throws -> [String: Any] {
        let title = try args.string("title", trimmed: true, nonEmpty: true)
        let parent = try args.optionalUUID("parent_id").map { try resolveBoard($0) }
        if let parent, !board.canAddBoard(under: parent.id) {
            throw ToolError("'\(board.path(of: parent.id))' is already at the deepest level (\(BoardSession.maxBoardDepth)); a sub-board cannot go under it.")
        }
        let before = Set(board.boards.map(\.id))
        await board.addBoard(title: title, parent: parent?.id)
        guard let created = board.boards.first(where: { !before.contains($0.id) }) else {
            throw ToolError("The board could not be created.")
        }
        let columns = orderedColumns(of: created.id).map(columnJSON)
        let item: [String: Any] = [
            "id": created.id.uuidString, "title": created.title, "columns": columns,
            "parent_id": created.parentID.map { $0.uuidString as Any } ?? NSNull(), "path": board.path(of: created.id)
        ]
        return ["created": item]
    }

    private func setParent(_ args: Args) async throws -> [String: Any] {
        let existing = try resolveBoard(args.uuid("board_id"))
        let parent = try args.optionalUUID("parent_id").map { try resolveBoard($0) }
        if let parent {
            if parent.id == existing.id || board.descendants(of: existing.id).contains(where: { $0.id == parent.id }) {
                throw ToolError("A board cannot be moved under itself or under one of its own sub-boards.")
            }
        }
        guard board.canSetParent(id: existing.id, to: parent?.id) else {
            throw ToolError("That would nest boards deeper than \(BoardSession.maxBoardDepth) levels.")
        }
        let position = try args.optionalInt("position")
        await board.setParent(id: existing.id, to: parent?.id, at: position)
        guard let moved = board.boards.first(where: { $0.id == existing.id }) else {
            throw ToolError("The board could not be moved.")
        }
        return ["moved": [
            "id": moved.id.uuidString, "title": moved.title,
            "parent_id": moved.parentID.map { $0.uuidString as Any } ?? NSNull(), "path": board.path(of: moved.id)
        ] as [String: Any]]
    }

    private func renameBoard(_ args: Args) async throws -> [String: Any] {
        let existing = try resolveBoard(args.uuid("board_id"))
        let title = try args.string("title", trimmed: true, nonEmpty: true)
        await board.renameBoard(id: existing.id, title: title)
        return ["renamed": ["id": existing.id.uuidString, "from": existing.title, "to": title]]
    }

    private func deleteBoard(_ args: Args) async throws -> [String: Any] {
        let existing = try resolveBoard(args.uuid("board_id"))
        let impact = board.deletionImpact(of: existing.id)
        await board.deleteBoard(id: existing.id)
        guard !board.boards.contains(where: { $0.id == existing.id }) else {
            throw ToolError("There must be at least one board left, so '\(existing.title)' was not deleted.")
        }
        return [
            "deleted_board": ["id": existing.id.uuidString, "title": existing.title],
            "boards_deleted": impact.boards,
            "columns_deleted": impact.columns,
            "cards_deleted": impact.cards
        ]
    }

    // MARK: - Lookups

    private func resolveBoard(_ id: UUID?) throws -> Board {
        if let id {
            guard let found = board.boards.first(where: { $0.id == id }) else {
                throw ToolError("No board with id \(id.uuidString). Call board_list_boards to see the valid ids.")
            }
            return found
        }
        guard let selected = board.selectedBoard else {
            throw ToolError("There is no board yet. Call board_create_board first.")
        }
        return selected
    }

    private func column(_ id: UUID) throws -> BoardColumn {
        guard let found = board.allColumns.first(where: { $0.id == id }) else {
            throw ToolError("No column with id \(id.uuidString). Call board_get_board to see the valid column ids.")
        }
        return found
    }

    private func card(_ id: UUID) throws -> BoardCard {
        guard let found = board.allCards.first(where: { $0.id == id }) else {
            throw ToolError("No card with id \(id.uuidString). Use board_get_board or board_search_cards to find card ids.")
        }
        return found
    }

    private func checklistItem(_ id: UUID) throws -> ChecklistItem {
        guard let found = board.allChecklistItems.first(where: { $0.id == id }) else {
            throw ToolError("No checklist item with id \(id.uuidString). The card's checklist is in board_get_board and board_search_cards.")
        }
        return found
    }

    private func orderedColumns(of boardID: UUID) -> [BoardColumn] {
        board.allColumns.filter { $0.boardID == boardID }.sorted { $0.position < $1.position }
    }

    // MARK: - Encoding

    private func formatter(dateOnly: Bool) -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = board.calendar.timeZone
        formatter.formatOptions = dateOnly ? [.withFullDate] : [.withInternetDateTime]
        return formatter
    }

    private func cardJSON(_ card: BoardCard) -> [String: Any] {
        let stamps = formatter(dateOnly: false)
        var entry: [String: Any] = [
            "id": card.id.uuidString,
            "column_id": card.columnID.uuidString,
            "title": card.title,
            "priority": card.priority,
            "labels": card.labels,
            "position": card.position,
            "created_at": stamps.string(from: card.createdAt),
            "updated_at": stamps.string(from: card.updatedAt)
        ]
        if !card.notes.isEmpty { entry["notes"] = card.notes }
        if let due = card.dueDate { entry["due_date"] = formatter(dateOnly: true).string(from: due) }
        let items = board.checklist(for: card.id)
        if !items.isEmpty {
            entry["checklist"] = items.map(itemJSON)
            entry["progress"] = progressJSON(card.id)
        }
        return entry
    }

    private func itemJSON(_ item: ChecklistItem) -> [String: Any] {
        ["id": item.id.uuidString, "text": item.text, "done": item.isDone]
    }

    /// `{"done": 2, "total": 5}`, or null when the card has no checklist.
    private func progressJSON(_ cardID: UUID) -> Any {
        let items = board.checklist(for: cardID)
        guard !items.isEmpty else { return NSNull() }
        return ["done": items.filter(\.isDone).count, "total": items.count]
    }

    private func columnJSON(_ column: BoardColumn) -> [String: Any] {
        var entry: [String: Any] = [
            "id": column.id.uuidString,
            "title": column.title,
            "position": column.position,
            "is_done": column.isDone
        ]
        if let limit = column.wipLimit { entry["wip_limit"] = limit }
        return entry
    }

    private static func encode(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Arguments

private struct ToolError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

/// A due date argument: `nil` value means "clear it".
private struct DueDate {
    let value: Date?
}

private struct Args {
    private let values: [String: Any]

    init(json: String) throws {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { values = [:]; return }
        guard let data = trimmed.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data),
              let object = parsed as? [String: Any] else {
            throw ToolError("The arguments are not valid JSON. Send a single JSON object, for example {\"title\": \"...\"}.")
        }
        values = object
    }

    func has(_ key: String) -> Bool { values[key] != nil && !(values[key] is NSNull) }

    private func raw(_ key: String) -> Any? {
        guard let value = values[key], !(value is NSNull) else { return nil }
        return value
    }

    func string(_ key: String, trimmed: Bool = false, nonEmpty: Bool = false) throws -> String {
        guard let value = raw(key) else { throw ToolError("Missing required argument '\(key)'.") }
        guard let text = value as? String else { throw ToolError("'\(key)' must be a string.") }
        let result = trimmed ? text.trimmingCharacters(in: .whitespacesAndNewlines) : text
        if nonEmpty && result.isEmpty { throw ToolError("'\(key)' must not be empty.") }
        return result
    }

    func optionalString(_ key: String) throws -> String? {
        guard let value = raw(key) else { return nil }
        guard let text = value as? String else { throw ToolError("'\(key)' must be a string.") }
        return text
    }

    func uuid(_ key: String) throws -> UUID {
        guard let value = raw(key) else { throw ToolError("Missing required argument '\(key)'.") }
        return try parseUUID(value, key)
    }

    func optionalUUID(_ key: String) throws -> UUID? {
        guard let value = raw(key) else { return nil }
        return try parseUUID(value, key)
    }

    private func parseUUID(_ value: Any, _ key: String) throws -> UUID {
        guard let text = value as? String, let id = UUID(uuidString: text.trimmingCharacters(in: .whitespaces)) else {
            throw ToolError("'\(key)' must be a UUID string such as 3F2504E0-4F89-41D3-9A0C-0305E82C3301.")
        }
        return id
    }

    func optionalInt(_ key: String) throws -> Int? {
        guard let value = raw(key) else { return nil }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue == number.doubleValue.rounded(), abs(number.doubleValue) < 1e9 else {
            throw ToolError("'\(key)' must be an integer.")
        }
        return number.intValue
    }

    func optionalBool(_ key: String) throws -> Bool? {
        guard let value = raw(key) else { return nil }
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
            throw ToolError("'\(key)' must be true or false.")
        }
        return number.boolValue
    }

    func optionalPriority() throws -> Int? {
        guard let value = try optionalInt("priority") else { return nil }
        guard (0...BoardToolbox.maxPriority).contains(value) else {
            throw ToolError("'priority' must be between 0 (none) and \(BoardToolbox.maxPriority) (highest).")
        }
        return value
    }

    func optionalLabels() throws -> [String]? {
        guard let value = raw("labels") else { return nil }
        guard let items = value as? [Any], items.allSatisfy({ $0 is String }) else {
            throw ToolError("'labels' must be an array of strings.")
        }
        var seen = Set<String>()
        var labels: [String] = []
        for item in items.compactMap({ $0 as? String }) {
            let label = item.trimmingCharacters(in: .whitespacesAndNewlines)
            if !label.isEmpty, seen.insert(label.lowercased()).inserted { labels.append(label) }
        }
        return labels
    }

    /// Returns nil when the key is absent. `null` or `""` means clear the date.
    func optionalDate(_ key: String) throws -> DueDate? {
        guard let value = values[key] else { return nil }
        if value is NSNull { return DueDate(value: nil) }
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw ToolError("'\(key)' must be an ISO-8601 date string such as 2026-12-31, or null to clear it.")
        }
        if text.isEmpty { return DueDate(value: nil) }
        if let date = Args.parseDate(text) { return DueDate(value: date) }
        throw ToolError("'\(key)' is not an ISO-8601 date. Use YYYY-MM-DD (for example 2026-12-31) or null to clear it.")
    }

    private static func parseDate(_ text: String) -> Date? {
        let full = ISO8601DateFormatter()
        full.formatOptions = [.withInternetDateTime]
        if let date = full.date(from: text) { return date }
        full.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = full.date(from: text) { return date }
        let day = ISO8601DateFormatter()
        day.formatOptions = [.withFullDate]
        day.timeZone = .current
        return day.date(from: text)
    }
}

// MARK: - Export

private extension BoardToolbox {
    private func exportMarkdown(_ args: Args) throws -> [String: Any] {
        let target = try resolveBoard(args.optionalUUID("board_id"))
        let snapshot = BoardExportSnapshot(session: board, rootID: target.id)
        var text = BoardExporter.markdown(snapshot) ?? ""
        let truncated = text.count > Self.exportLimit
        if truncated { text = String(text.prefix(Self.exportLimit)) }
        var result: [String: Any] = ["board_id": target.id.uuidString, "markdown": text]
        if truncated { result["note"] = "Truncated to the first \(Self.exportLimit) characters. Use board_get_board or board_search_cards for the rest." }
        return result
    }
}

// MARK: - Specs

private extension BoardToolbox {
    static func specs() -> [AIToolSpec] {
        let id = "UUID string"
        let board = ["board_id": prop("string", "Board id (\(id)). Defaults to the selected board.")]
        let card = ["card_id": prop("string", "Card id (\(id)).")]
        let column = ["column_id": prop("string", "Column id (\(id)).")]
        let title = prop("string", "Title.")
        let cardFields: [String: [String: Any]] = [
            "notes": prop("string", "Free-text notes."),
            "priority": ["type": "integer", "minimum": 0, "maximum": maxPriority,
                         "description": "0 = none ... 3 = highest."],
            "due_date": prop("string", "ISO-8601 date, e.g. 2026-12-31."),
            "labels": ["type": "array", "items": ["type": "string"], "description": "Labels."]
        ]
        return [
            spec("list_boards", "List all boards with their ids, parent_id, path (e.g. 'IDBi › id-backend') and depth, and which one is selected.", [:], [], readOnly: true),
            spec("get_board", "Get a board with its columns and cards. Use it to learn column and card ids.",
                 board, [], readOnly: true),
            spec("export_markdown", "Export a board and its sub-boards as Markdown (columns, cards with priority, due date, labels, notes and checklists). Read-only; handy to read or summarise a whole board.",
                 board, [], readOnly: true),
            spec("search_cards", "Search cards by words in title, notes or labels (max \(searchLimit) results).",
                 board.merging(["query": prop("string", "Words to look for; all must match. Empty matches every card.")]) { $1 },
                 ["query"], readOnly: true),
            spec("create_card", "Create a card at the bottom of a column.",
                 column.merging(["title": title]) { $1 }.merging(cardFields) { $1 }, ["column_id", "title"]),
            spec("update_card", "Edit a card. Only the given fields change; due_date null clears the date.",
                 card.merging(["title": title]) { $1 }.merging(cardFields) { $1 }, ["card_id"]),
            spec("move_card", "Move a card to a column (same or other board), optionally at a 0-based position.",
                 card.merging(column) { $1 }.merging(["position": ["type": "integer", "minimum": 0,
                     "description": "0 = top. Defaults to the bottom."]]) { $1 }, ["card_id", "column_id"]),
            spec("delete_card", "Permanently delete a card.", card, ["card_id"]),
            spec("add_checklist_item", "Add an item at the end of a card's checklist. A card's progress is done/total items.",
                 card.merging(["text": prop("string", "Item text.")]) { $1 }, ["card_id", "text"]),
            spec("toggle_checklist_item", "Mark a checklist item done or not done. Without done it flips the current state.",
                 ["item_id": prop("string", "Checklist item id (\(id))."), "done": ["type": "boolean", "description": "Desired state."]],
                 ["item_id"]),
            spec("delete_checklist_item", "Delete a checklist item.",
                 ["item_id": prop("string", "Checklist item id (\(id)).")], ["item_id"]),
            spec("create_column", "Add a column at the end of a board.",
                 board.merging(["title": title]) { $1 }, ["title"]),
            spec("rename_column", "Rename a column.", column.merging(["title": title]) { $1 }, ["column_id", "title"]),
            spec("delete_column",
                 "Delete a column. Its cards are deleted too unless move_cards_to names another column of the same board. The last column of a board cannot be deleted.",
                 column.merging(["move_cards_to": prop("string", "Column id (\(id)) that receives the cards.")]) { $1 },
                 ["column_id"]),
            spec("create_board", "Create a board with the default columns (To Do, Doing, Done) and select it. With parent_id it becomes a sub-board (max \(BoardSession.maxBoardDepth) levels).",
                 ["title": title, "parent_id": prop("string", "Parent board id (\(id)). Omit for a top-level board.")], ["title"]),
            spec("set_parent", "Nest a board under another (parent_id) or make it top-level (parent_id null or omitted). Max \(BoardSession.maxBoardDepth) levels, no cycles.",
                 ["board_id": prop("string", "Board id (\(id))."),
                  "parent_id": prop("string", "New parent board id. Null or omitted makes it top-level."),
                  "position": ["type": "integer", "minimum": 0, "description": "0-based place among the new siblings. Defaults to the end."]],
                 ["board_id"]),
            spec("rename_board", "Rename a board.",
                 ["board_id": prop("string", "Board id (\(id)).")].merging(["title": title]) { $1 }, ["board_id", "title"]),
            spec("delete_board", "Permanently delete a board with its sub-boards, columns and cards. The last board cannot be deleted.",
                 ["board_id": prop("string", "Board id (\(id)).")], ["board_id"])
        ]
    }

    static func prop(_ type: String, _ description: String) -> [String: Any] {
        ["type": type, "description": description]
    }

    static func spec(_ name: String, _ description: String, _ properties: [String: [String: Any]],
                     _ required: [String], readOnly: Bool = false) -> AIToolSpec {
        let schema: [String: Any] = [
            "type": "object", "properties": properties, "required": required, "additionalProperties": false
        ]
        let data = (try? JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys])) ?? Data("{}".utf8)
        return AIToolSpec(name: prefix + name, description: description,
                             inputSchemaJSON: String(decoding: data, as: UTF8.self), readOnly: readOnly)
    }
}

// swiftlint:enable file_length line_length type_body_length
