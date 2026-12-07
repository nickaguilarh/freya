import Foundation

/// Light Markdown for chat replies and teleprompter scripts. Inline styles (bold, italic, code,
/// links) are real Markdown; block syntax is flattened to plain lines: headings become bold lines
/// and bullets become "•". Unparseable text is shown as typed.
enum MarkdownText {
    static func attributed(_ source: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible)
        return (try? AttributedString(markdown: flatten(source), options: options)) ?? AttributedString(source)
    }

    /// Turns block markers into inline ones so the inline parser can render the whole text.
    static func flatten(_ source: String) -> String {
        var inFence = false
        let lines = source.components(separatedBy: "\n").compactMap { line -> String? in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") { inFence.toggle(); return nil } // drop the fence markers
            if inFence { return "`\(trimmed)`" }
            if let heading = trimmed.firstMatch(of: #/^#{1,6}\s+(.*)$/#) { return "**\(heading.1)**" }
            if let bullet = trimmed.firstMatch(of: #/^[-*+]\s+(.*)$/#) { return "• \(bullet.1)" }
            if trimmed.firstMatch(of: #/^(-{3,}|\*{3,})$/#) != nil { return "" }
            return line
        }
        return lines.joined(separator: "\n")
    }
}
