import Foundation

/// What an import will create: new boards (with sub-boards, columns, cards and checklists) and how much of it.
struct BoardImportPlan: Equatable, Sendable {
    var boards: [BoardNode]
    var boardCount: Int
    var columnCount: Int
    var cardCount: Int
    var checklistCount: Int
}

enum BoardImportError: Error, Equatable, LocalizedError {
    case tooLarge
    case empty
    case unsupportedVersion(Int)

    var errorDescription: String? {
        switch self {
        case .tooLarge: "The file is too large to import (the limit is \(BoardImporter.maxBytes / 1_048_576) MB)."
        case .empty: "No board found in the file."
        case .unsupportedVersion(let version): "This file uses a newer board format (version \(version))."
        }
    }
}

/// Reads the JSON and the Markdown that `BoardExporter` writes. Tolerant: unknown lines and keys are ignored and
/// everything is trimmed, clamped and capped, so a hostile file can only produce a small, well-formed plan.
enum BoardImporter {
    static let maxBytes = 5 * 1_048_576
    static let maxBoards = 50
    static let maxColumnsPerBoard = 50
    static let maxCards = 2_000
    static let maxChecklistItemsPerCard = 100
    static let maxChecklistItems = 5_000
    static let maxTitle = 200
    static let maxNotes = 10_000
    static let maxLabels = 20
    static let maxLabelLength = 50
    static let maxPriority = 3
    static let maxWIPLimit = 10_000

    static func plan(from data: Data, timeZone: TimeZone = .current) throws -> BoardImportPlan {
        guard data.count <= maxBytes else { throw BoardImportError.tooLarge }
        let text = String(decoding: data, as: UTF8.self)
        let roots: [BoardNode]
        if text.drop(while: { $0.isWhitespace || $0 == "\u{FEFF}" }).first == "{" {
            roots = try decodeJSON(data, timeZone: timeZone)
        } else {
            roots = MarkdownReader(timeZone: timeZone).read(text)
        }
        var limits = Counter()
        let cleaned = roots.compactMap { clean($0, depth: 1, counter: &limits) }
        guard !cleaned.isEmpty else { throw BoardImportError.empty }
        return BoardImportPlan(boards: cleaned, boardCount: limits.boards, columnCount: limits.columns,
                               cardCount: limits.cards, checklistCount: limits.items)
    }

    // MARK: JSON

    private struct Document: Decodable {
        var format: String?
        var version: Int?
        var boards: [BoardNode]?
    }

    private static func decodeJSON(_ data: Data, timeZone: TimeZone) throws -> [BoardNode] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            guard let date = parseDate(text, timeZone: timeZone) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a date"))
            }
            return date
        }
        guard let document = try? decoder.decode(Document.self, from: data), document.format == BoardExporter.formatName else {
            throw BoardImportError.empty
        }
        if let version = document.version, version > BoardExporter.version { throw BoardImportError.unsupportedVersion(version) }
        return document.boards ?? []
    }

    static func parseDate(_ text: String, timeZone: TimeZone) -> Date? {
        let value = text.trimmingCharacters(in: .whitespaces)
        let full = ISO8601DateFormatter()
        full.formatOptions = [.withInternetDateTime]
        if let date = full.date(from: value) { return date }
        full.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = full.date(from: value) { return date }
        let day = ISO8601DateFormatter()
        day.formatOptions = [.withFullDate]
        day.timeZone = timeZone
        return day.date(from: value)
    }

    // MARK: Cleaning

    private struct Counter {
        var boards = 0
        var columns = 0
        var cards = 0
        var items = 0
    }

    private static func title(_ text: String) -> String? {
        let single = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return single.isEmpty ? nil : String(single.prefix(maxTitle))
    }

    private static func color(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespaces), text.count == 7, text.hasPrefix("#"),
              text.dropFirst().allSatisfy(\.isHexDigit) else { return nil }
        return text.uppercased()
    }

    private static func clean(_ board: BoardNode, depth: Int, counter: inout Counter) -> BoardNode? {
        guard depth <= BoardExporter.maxDepth, counter.boards < maxBoards, let name = title(board.title) else { return nil }
        counter.boards += 1
        var result = BoardNode(title: name, colorHex: color(board.colorHex))
        for column in board.columns.prefix(maxColumnsPerBoard) {
            if let cleaned = clean(column, counter: &counter) { result.columns.append(cleaned) }
        }
        for child in board.children {
            if let cleaned = clean(child, depth: depth + 1, counter: &counter) { result.children.append(cleaned) }
        }
        return result
    }

    private static func clean(_ column: BoardColumnNode, counter: inout Counter) -> BoardColumnNode? {
        guard let name = title(column.title) else { return nil }
        counter.columns += 1
        var result = BoardColumnNode(title: name, colorHex: color(column.colorHex), isDone: column.isDone)
        if let limit = column.wipLimit, limit > 0 { result.wipLimit = min(limit, maxWIPLimit) }
        for card in column.cards where counter.cards < maxCards {
            if let cleaned = clean(card, counter: &counter) { result.cards.append(cleaned) }
        }
        return result
    }

    private static func clean(_ card: BoardCardNode, counter: inout Counter) -> BoardCardNode? {
        guard let name = title(card.title) else { return nil }
        counter.cards += 1
        var result = BoardCardNode(title: name)
        result.notes = String(card.notes.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxNotes))
        result.priority = min(max(card.priority, 0), maxPriority)
        result.dueDate = card.dueDate
        var labels: [String] = []
        for label in card.labels {
            guard labels.count < maxLabels, let text = title(label) else { continue }
            let short = String(text.prefix(maxLabelLength))
            if !labels.contains(short) { labels.append(short) }
        }
        result.labels = labels
        for item in card.checklist.prefix(maxChecklistItemsPerCard) where counter.items < maxChecklistItems {
            guard let text = title(item.text) else { continue }
            counter.items += 1
            result.checklist.append(BoardChecklistNode(text: text, isDone: item.isDone))
        }
        return result
    }
}

// MARK: - Markdown

private final class BoardDraft {
    let level: Int
    var node: BoardNode
    var children: [BoardDraft] = []
    var columns: [ColumnDraft] = []

    init(level: Int, title: String) {
        self.level = level
        node = BoardNode(title: title)
    }

    func built() -> BoardNode {
        var result = node
        result.columns = columns.map(\.node)
        result.children = children.map { $0.built() }
        return result
    }
}

private final class ColumnDraft {
    var node: BoardColumnNode
    init(title: String, isDone: Bool) { node = BoardColumnNode(title: title, isDone: isDone) }
}

private struct MarkdownReader {
    let timeZone: TimeZone

    private var roots: [BoardDraft] = []
    private var stack: [BoardDraft] = []
    private var column: ColumnDraft?
    private var card: BoardCardNode?
    private var inNotes = false
    private var notesLines: [String] = []

    init(timeZone: TimeZone) { self.timeZone = timeZone }

    func read(_ text: String) -> [BoardNode] {
        var reader = self
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        for line in lines { reader.handle(String(line)) }
        reader.finishCard()
        return reader.roots.map { $0.built() }
    }

    private mutating func handle(_ raw: String) {
        let line = raw.hasPrefix("\u{FEFF}") ? String(raw.dropFirst()) : raw
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if inNotes {
            if trimmed.isEmpty { notesLines.append(""); return }
            if line.hasPrefix("    ") || line.hasPrefix("\t") {
                notesLines.append(String(line.hasPrefix("\t") ? line.dropFirst() : line.dropFirst(4)))
                return
            }
        }
        guard !trimmed.isEmpty else { return }
        if !line.hasPrefix(" "), !line.hasPrefix("\t") {
            if let (level, text) = Self.heading(trimmed) {
                heading(level: level, text: text)
            } else if let item = Self.listItem(trimmed) {
                startCard(title: item.text)
            } else if card == nil {
                attribute(trimmed)
            }
        } else if card != nil {
            cardDetail(trimmed)
        }
    }

    // MARK: Headings

    private static func heading(_ trimmed: String) -> (Int, String)? {
        let hashes = trimmed.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " " else { return nil }
        return (hashes, trimmed.dropFirst(hashes).trimmingCharacters(in: .whitespaces))
    }

    private mutating func heading(level: Int, text: String) {
        finishCard()
        column = nil
        if level % 2 == 1 {
            while let last = stack.last, last.level >= level { stack.removeLast() }
            let draft = BoardDraft(level: level, title: text)
            if let parent = stack.last { parent.children.append(draft) } else { roots.append(draft) }
            stack.append(draft)
        } else {
            let board = ensureBoard()
            let done = text.hasSuffix("✓")
            let name = done ? String(text.dropLast()).trimmingCharacters(in: .whitespaces) : text
            let draft = ColumnDraft(title: name, isDone: done)
            board.columns.append(draft)
            column = draft
        }
    }

    private mutating func ensureBoard() -> BoardDraft {
        if let last = stack.last { return last }
        let draft = BoardDraft(level: 1, title: "Imported board")
        roots.append(draft)
        stack.append(draft)
        return draft
    }

    private mutating func ensureColumn() -> ColumnDraft {
        if let column { return column }
        let draft = ColumnDraft(title: "Imported", isDone: false)
        ensureBoard().columns.append(draft)
        column = draft
        return draft
    }

    /// `color:` and `wip:` right under a board or column heading.
    private mutating func attribute(_ trimmed: String) {
        guard let (key, value) = Self.keyValue(trimmed) else { return }
        if let column {
            if key == "color" { column.node.colorHex = value }
            if key == "wip" { column.node.wipLimit = Int(value) }
        } else if key == "color", let board = stack.last {
            board.node.colorHex = value
        }
    }

    // MARK: Cards

    private static func listItem(_ trimmed: String) -> (checked: Bool?, text: String)? {
        guard let first = trimmed.first, "-*+".contains(first), trimmed.dropFirst().first == " " else { return nil }
        var rest = trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces)
        var checked: Bool?
        let lower = rest.lowercased()
        if lower.hasPrefix("[x]") || lower.hasPrefix("[ ]") {
            checked = lower.hasPrefix("[x]")
            rest = String(rest.dropFirst(3)).trimmingCharacters(in: .whitespaces)
        }
        return (checked, rest)
    }

    private mutating func startCard(title: String) {
        finishCard()
        _ = ensureColumn()
        card = BoardCardNode(title: title)
    }

    private mutating func finishCard() {
        flushNotes()
        guard let finished = card else { return }
        column?.node.cards.append(finished)
        card = nil
    }

    private mutating func flushNotes() {
        guard inNotes else { return }
        while notesLines.last?.isEmpty == true { notesLines.removeLast() }
        card?.notes = notesLines.joined(separator: "\n")
        inNotes = false
        notesLines = []
    }

    private mutating func cardDetail(_ trimmed: String) {
        flushNotes()
        if let item = Self.listItem(trimmed) {
            card?.checklist.append(BoardChecklistNode(text: item.text, isDone: item.checked ?? false))
        } else if let (key, value) = Self.keyValue(trimmed) {
            switch key {
            case "priority": card?.priority = Int(value) ?? 0
            case "due":
                let zone = timeZone
                card?.dueDate = BoardImporter.parseDate(value, timeZone: zone)
            case "labels": card?.labels = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            case "notes":
                inNotes = true
                notesLines = value.isEmpty ? [] : [value]
            default: break
            }
        }
    }

    private static func keyValue(_ trimmed: String) -> (String, String)? {
        guard let colon = trimmed.firstIndex(of: ":") else { return nil }
        let key = trimmed[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
        guard ["color", "wip", "priority", "due", "labels", "notes"].contains(key) else { return nil }
        return (key, trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces))
    }
}
