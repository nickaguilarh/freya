import Foundation

/// Turns written text into what a voice should read: numbers become words and a few common abbreviations
/// and symbols are expanded. Kokoro runs without FluidAudio's `NemoTextProcessing` (it clashes with libsql's Rust
/// runtime), so this covers the usual cases in Spanish and English. Anything it doesn't recognize is left as is.
enum SpeechTextNormalizer {
    static func normalize(_ text: String, language: String?) -> String {
        let spanish = language?.lowercased().hasPrefix("es") == true
        var out = replace(in: text, rules: spanish ? spanishRules : englishRules)
        out = spellNumbers(in: out, spanish: spanish)
        return out
    }

    // MARK: Abbreviations and symbols

    private typealias Rule = (pattern: String, replacement: String)

    private static let spanishRules: [Rule] = [
        (#"(?<=\d)\s?%"#, " por ciento"),
        (#"\bSr\."#, "señor"), (#"\bSra\."#, "señora"), (#"\bSrta\."#, "señorita"),
        (#"\bDr\."#, "doctor"), (#"\bDra\."#, "doctora"), (#"\bUd\."#, "usted"), (#"\bUds\."#, "ustedes"),
        (#"\betc\."#, "etcétera."), (#"\bp\. ?ej\."#, "por ejemplo"), (#"\bEE\. ?UU\."#, "Estados Unidos"),
    ]

    private static let englishRules: [Rule] = [
        (#"(?<=\d)\s?%"#, " percent"),
        (#"\bMr\."#, "mister"), (#"\bMrs\."#, "missus"), (#"\bMs\."#, "miss"), (#"\bDr\."#, "doctor"),
        (#"\betc\."#, "et cetera."), (#"\be\.g\."#, "for example"), (#"\bi\.e\."#, "that is"),
    ]

    private static func replace(in text: String, rules: [Rule]) -> String {
        var out = text
        for rule in rules {
            guard let regex = try? NSRegularExpression(pattern: rule.pattern) else { continue }
            let range = NSRange(out.startIndex..., in: out)
            out = regex.stringByReplacingMatches(in: out, range: range,
                                                 withTemplate: NSRegularExpression.escapedTemplate(for: rule.replacement))
        }
        return out
    }

    // MARK: Numbers

    /// A number not glued to letters or other digits: `2026`, `3,5`, `1.250.000`.
    private static let numberPattern = #"(?<![\p{L}\d.,])\d+(?:[.,]\d+)*(?![\p{L}\d])"#
    /// Beyond this many digits (phone numbers, ids) the digits are read one by one.
    private static let maxSpelledDigits = 15

    private static func spellNumbers(in text: String, spanish: Bool) -> String {
        guard let regex = try? NSRegularExpression(pattern: numberPattern) else { return text }
        let formatter = NumberFormatter()
        formatter.numberStyle = .spellOut
        formatter.locale = Locale(identifier: spanish ? "es_ES" : "en_US")

        var out = text
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches.reversed() { // from the end, so earlier ranges stay valid
            guard let range = Range(match.range, in: out) else { continue }
            let spoken = speak(String(out[range]), spanish: spanish, formatter: formatter)
            out.replaceSubrange(range, with: spoken)
        }
        return out
    }

    private static func speak(_ token: String, spanish: Bool, formatter: NumberFormatter) -> String {
        let thousands: Character = spanish ? "." : ","
        let parts = token.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "." || $0 == "," }).map(String.init)
        var integer = token
        var fraction: String?

        if parts.count > 1 {
            let groupedThousands = token.allSatisfy { $0.isNumber || $0 == thousands }
                && parts.dropFirst().allSatisfy { $0.count == 3 } && (1...3).contains(parts[0].count)
            if groupedThousands {
                integer = parts.joined()
            } else if parts.count == 2 {
                (integer, fraction) = (parts[0], parts[1])
            } else {
                return token // mixed separators: not worth guessing
            }
        }

        let whole = readInteger(integer, formatter: formatter)
        guard let fraction else { return whole }
        let digits = fraction.compactMap { $0.wholeNumberValue }.compactMap { formatter.string(from: NSNumber(value: $0)) }
        return "\(whole) \(spanish ? "coma" : "point") \(digits.joined(separator: " "))"
    }

    private static func readInteger(_ digits: String, formatter: NumberFormatter) -> String {
        let leadingZero = digits.count > 1 && digits.hasPrefix("0")
        guard !leadingZero, digits.count <= maxSpelledDigits, let value = Int64(digits),
              let words = formatter.string(from: NSNumber(value: value)) else {
            return digits.compactMap { $0.wholeNumberValue }
                .compactMap { formatter.string(from: NSNumber(value: $0)) }.joined(separator: " ")
        }
        return words
    }
}
