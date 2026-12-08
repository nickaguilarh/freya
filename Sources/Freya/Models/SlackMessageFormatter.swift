import Foundation

/// Builds Slack mrkdwn messages for cards and boards. Pure: no I/O, no clock.
enum SlackMessageFormatter {
    static let notesLimit = 280
    static let summaryCardLimit = 25

    /// Slack only needs `&`, `<` and `>` escaped; `&` goes first.
    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func priorityName(_ priority: Int) -> String? {
        switch priority {
        case 1: "Low"
        case 2: "Medium"
        case 3...: "High"
        default: nil
        }
    }

    static func card(_ card: BoardCard, board: Board, column: BoardColumn, calendar: Calendar = .current) -> String {
        var lines = ["*\(escape(card.title))*", "\(escape(board.title)) › \(escape(column.title))"]
        if let priority = priorityName(card.priority) { lines.append("Priority: \(priority)") }
        if let due = card.dueDate { lines.append("Due: \(dateString(due, calendar))") }
        let labels = card.labels.filter { !$0.isEmpty }
        if !labels.isEmpty { lines.append("Labels: " + labels.map { "`\(escape($0))`" }.joined(separator: " ")) }
        let notes = trimmed(card.notes)
        if !notes.isEmpty { lines.append(notes) }
        return lines.joined(separator: "\n")
    }

    static func boardSummary(board: Board, columns: [BoardColumn], cards: [BoardCard], calendar: Calendar = .current) -> String {
        let ordered = columns.sorted { $0.position < $1.position }
        let byColumn = Dictionary(grouping: cards, by: \.columnID)
        var lines = ["*\(escape(board.title))*"]
        for column in ordered {
            lines.append("• \(escape(column.title)): \(byColumn[column.id]?.count ?? 0)")
        }
        let open = ordered.filter { !$0.isDone }.flatMap { column in
            (byColumn[column.id] ?? []).sorted { $0.position < $1.position }
        }
        if !open.isEmpty {
            lines.append("")
            lines.append("*Open cards*")
            for card in open.prefix(summaryCardLimit) {
                var line = "• \(escape(card.title))"
                var details: [String] = []
                if let priority = priorityName(card.priority) { details.append(priority) }
                if let due = card.dueDate { details.append("due \(dateString(due, calendar))") }
                if !details.isEmpty { line += " (\(details.joined(separator: ", ")))" }
                lines.append(line)
            }
            if open.count > summaryCardLimit { lines.append("…and \(open.count - summaryCardLimit) more") }
        }
        return lines.joined(separator: "\n")
    }

    private static func trimmed(_ notes: String) -> String {
        let clean = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count > notesLimit else { return escape(clean) }
        return escape(String(clean.prefix(notesLimit))) + "…"
    }

    private static func dateString(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
