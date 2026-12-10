import Foundation

// MARK: - Transfer tree

/// One checklist step in the transfer tree. The tree is what both file formats read and write; ids are only
/// informative (exports include them, imports ignore them and the board session makes fresh ones).
struct BoardChecklistNode: Codable, Equatable, Sendable {
    var id: UUID?
    var text: String
    var isDone: Bool

    init(id: UUID? = nil, text: String, isDone: Bool = false) {
        self.id = id
        self.text = text
        self.isDone = isDone
    }

    enum CodingKeys: String, CodingKey { case id, text, isDone = "done" }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.lenient(UUID.self, .id)
        text = values.lenient(String.self, .text) ?? ""
        isDone = values.lenient(Bool.self, .isDone) ?? false
    }
}

struct BoardCardNode: Codable, Equatable, Sendable {
    var id: UUID?
    var title: String
    var notes: String
    var priority: Int
    var dueDate: Date?
    var labels: [String]
    var checklist: [BoardChecklistNode]

    init(id: UUID? = nil, title: String, notes: String = "", priority: Int = 0, dueDate: Date? = nil,
         labels: [String] = [], checklist: [BoardChecklistNode] = []) {
        self.id = id
        self.title = title
        self.notes = notes
        self.priority = priority
        self.dueDate = dueDate
        self.labels = labels
        self.checklist = checklist
    }

    enum CodingKeys: String, CodingKey { case id, title, notes, priority, dueDate = "due_date", labels, checklist }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.lenient(UUID.self, .id)
        title = values.lenient(String.self, .title) ?? ""
        notes = values.lenient(String.self, .notes) ?? ""
        priority = values.lenient(Int.self, .priority) ?? 0
        dueDate = values.lenient(Date.self, .dueDate)
        labels = values.lenient([String].self, .labels) ?? []
        checklist = values.lenient([BoardChecklistNode].self, .checklist) ?? []
    }
}

struct BoardColumnNode: Codable, Equatable, Sendable {
    var id: UUID?
    var title: String
    var colorHex: String?
    var isDone: Bool
    var wipLimit: Int?
    var cards: [BoardCardNode]

    init(id: UUID? = nil, title: String, colorHex: String? = nil, isDone: Bool = false, wipLimit: Int? = nil, cards: [BoardCardNode] = []) {
        self.id = id
        self.title = title
        self.colorHex = colorHex
        self.isDone = isDone
        self.wipLimit = wipLimit
        self.cards = cards
    }

    enum CodingKeys: String, CodingKey { case id, title, colorHex = "color", isDone = "done", wipLimit = "wip_limit", cards }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.lenient(UUID.self, .id)
        title = values.lenient(String.self, .title) ?? ""
        colorHex = values.lenient(String.self, .colorHex)
        isDone = values.lenient(Bool.self, .isDone) ?? false
        wipLimit = values.lenient(Int.self, .wipLimit)
        cards = values.lenient([BoardCardNode].self, .cards) ?? []
    }
}

struct BoardNode: Codable, Equatable, Sendable {
    var id: UUID?
    var title: String
    var colorHex: String?
    var columns: [BoardColumnNode]
    var children: [BoardNode]

    init(id: UUID? = nil, title: String, colorHex: String? = nil, columns: [BoardColumnNode] = [], children: [BoardNode] = []) {
        self.id = id
        self.title = title
        self.colorHex = colorHex
        self.columns = columns
        self.children = children
    }

    enum CodingKeys: String, CodingKey { case id, title, colorHex = "color", columns, children = "boards" }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.lenient(UUID.self, .id)
        title = values.lenient(String.self, .title) ?? ""
        colorHex = values.lenient(String.self, .colorHex)
        columns = values.lenient([BoardColumnNode].self, .columns) ?? []
        children = values.lenient([BoardNode].self, .children) ?? []
    }

    /// The same tree without ids (what an import produces), for comparing an export with what was imported.
    var withoutIDs: BoardNode {
        var copy = self
        copy.id = nil
        copy.columns = columns.map { column in
            var next = column
            next.id = nil
            next.cards = column.cards.map { card in
                var item = card
                item.id = nil
                item.checklist = card.checklist.map { BoardChecklistNode(text: $0.text, isDone: $0.isDone) }
                return item
            }
            return next
        }
        copy.children = children.map(\.withoutIDs)
        return copy
    }
}

extension KeyedDecodingContainer {
    /// A value of the wrong type or a missing key is `nil` instead of an error, so hostile files never throw halfway.
    func lenient<T: Decodable>(_ type: T.Type, _ key: Key) -> T? {
        (try? decodeIfPresent(type, forKey: key)) ?? nil
    }
}

// MARK: - Snapshot

/// A board and everything below it, copied out of the session so the exporter stays pure.
struct BoardExportSnapshot: Equatable, Sendable {
    var rootID: UUID
    var boards: [Board]
    var columns: [BoardColumn]
    var cards: [BoardCard]
    var items: [ChecklistItem]
    /// Used for the date-only `due:` lines of the Markdown.
    var timeZone: TimeZone = .current
}

// MARK: - Exporter

enum BoardExporter {
    static let formatName = "freya-board"
    static let version = 1
    /// Sub-boards below this level are left out (the app never creates them).
    static let maxDepth = 3

    /// The snapshot as a tree, or nil when the root board is not in it.
    static func tree(from snapshot: BoardExportSnapshot) -> BoardNode? {
        guard let root = snapshot.boards.first(where: { $0.id == snapshot.rootID }) else { return nil }
        var seen: Set<UUID> = []
        return node(for: root, in: snapshot, depth: 1, seen: &seen)
    }

    private static func node(for board: Board, in snapshot: BoardExportSnapshot, depth: Int, seen: inout Set<UUID>) -> BoardNode {
        seen.insert(board.id)
        let columns = snapshot.columns.filter { $0.boardID == board.id }.sorted { $0.position < $1.position }.map { column in
            BoardColumnNode(
                id: column.id, title: column.title, colorHex: column.colorHex, isDone: column.isDone, wipLimit: column.wipLimit,
                cards: snapshot.cards.filter { $0.columnID == column.id }.sorted { $0.position < $1.position }.map { card in
                    BoardCardNode(
                        id: card.id, title: card.title, notes: card.notes, priority: card.priority, dueDate: card.dueDate, labels: card.labels,
                        checklist: snapshot.items.filter { $0.cardID == card.id }.sorted { $0.position < $1.position }
                            .map { BoardChecklistNode(id: $0.id, text: $0.text, isDone: $0.isDone) }
                    )
                }
            )
        }
        var children: [BoardNode] = []
        if depth < maxDepth {
            let subs = snapshot.boards.filter { $0.parentID == board.id && !seen.contains($0.id) }
                .sorted { ($0.position, $0.createdAt) < ($1.position, $1.createdAt) }
            for sub in subs where !seen.contains(sub.id) {
                children.append(node(for: sub, in: snapshot, depth: depth + 1, seen: &seen))
            }
        }
        return BoardNode(id: board.id, title: board.title, colorHex: board.colorHex, columns: columns, children: children)
    }

    // MARK: JSON

    private struct Document: Codable {
        var format: String
        var version: Int
        var boards: [BoardNode]
    }

    static func json(_ snapshot: BoardExportSnapshot) -> Data? {
        tree(from: snapshot).flatMap { json($0) }
    }

    /// Versioned, pretty printed, keys sorted so two exports of the same board are byte-identical.
    static func json(_ root: BoardNode) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(Document(format: formatName, version: version, boards: [root]))
    }

    // MARK: Markdown

    static func markdown(_ snapshot: BoardExportSnapshot) -> String? {
        tree(from: snapshot).map { markdown($0, timeZone: snapshot.timeZone) }
    }

    /// A board is a heading of level 1, 3 or 5 (by depth) and its columns the next level down (2, 4, 6), so a
    /// heading's level tells boards and columns apart. Cards are `- [ ]` lines with indented details.
    static func markdown(_ root: BoardNode, timeZone: TimeZone = .current) -> String {
        var lines: [String] = []
        write(root, depth: 1, timeZone: timeZone, into: &lines)
        return lines.joined(separator: "\n") + "\n"
    }

    private static func write(_ board: BoardNode, depth: Int, timeZone: TimeZone, into lines: inout [String]) {
        let level = 2 * depth - 1
        if !lines.isEmpty { lines.append("") }
        lines.append(String(repeating: "#", count: level) + " " + oneLine(board.title))
        if let hex = board.colorHex { lines.append("color: \(oneLine(hex))") }
        for column in board.columns {
            lines.append("")
            lines.append(String(repeating: "#", count: level + 1) + " " + oneLine(column.title) + (column.isDone ? " ✓" : ""))
            if let hex = column.colorHex { lines.append("color: \(oneLine(hex))") }
            if let limit = column.wipLimit { lines.append("wip: \(limit)") }
            for card in column.cards { write(card, timeZone: timeZone, into: &lines) }
        }
        if depth < maxDepth {
            for child in board.children { write(child, depth: depth + 1, timeZone: timeZone, into: &lines) }
        }
    }

    private static func write(_ card: BoardCardNode, timeZone: TimeZone, into lines: inout [String]) {
        lines.append("- [ ] " + oneLine(card.title))
        if card.priority != 0 { lines.append("  priority: \(card.priority)") }
        if let due = card.dueDate {
            let formatter = ISO8601DateFormatter()
            formatter.timeZone = timeZone
            formatter.formatOptions = [.withFullDate]
            lines.append("  due: \(formatter.string(from: due))")
        }
        let labels = card.labels.map { oneLine($0).replacingOccurrences(of: ",", with: " ") }.filter { !$0.isEmpty }
        if !labels.isEmpty { lines.append("  labels: " + labels.joined(separator: ", ")) }
        let notes = card.notes.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if !notes.isEmpty {
            let parts = notes.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            if parts.count == 1 {
                lines.append("  notes: \(notes)")
            } else {
                lines.append("  notes:")
                for part in parts { lines.append("    " + part) }
            }
        }
        for item in card.checklist {
            lines.append("  - [\(item.isDone ? "x" : " ")] " + oneLine(item.text))
        }
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}
