import Foundation

/// Port: one prompt in, one text out, no tools and no chat history. Implemented by the assistant client.
@MainActor
protocol TextCompletionPort: AnyObject {
    func complete(prompt: String, system: String) async throws -> String
}

/// In-memory fake: returns `reply` (or throws `error`) and records what it was asked.
@MainActor
final class InMemoryTextCompletion: TextCompletionPort {
    var reply = ""
    var error: Error?
    private(set) var prompts: [String] = []
    private(set) var systems: [String] = []

    func complete(prompt: String, system: String) async throws -> String {
        prompts.append(prompt)
        systems.append(system)
        if let error { throw error }
        return reply
    }
}

struct CardRewrite: Equatable {
    let title: String
    let notes: String
    /// Rewritten subtasks, same count and order as the input.
    let items: [String]
}

enum CardRewriteError: Error, Equatable, LocalizedError {
    case nothingToRewrite
    case unreadableReply

    var errorDescription: String? {
        switch self {
        case .nothingToRewrite: "Write a title or notes first."
        case .unreadableReply: "The assistant's reply could not be read. Try again."
        }
    }
}

/// Use case: rewrite a card's title and notes with the assistant. Keeps the language and the facts, fixes
/// clarity. The result is a proposal; the caller decides whether to apply it.
@MainActor
final class CardRewriter {
    static let system = """
    You are an editor for task cards. Rewrite them so they are clearly better, not copied back. \
    Keep the original language and every fact, name, link, number and date; never invent details. \
    Title: one line, at most 8 words, starting with an action verb (infinitive or imperative in the card's language). \
    Notes: restructure into short, clear sentences or a tidy bullet list; expand abbreviations and fix spelling, \
    grammar and punctuation; put the goal first, then the details. Keep links and Markdown. Empty notes stay empty. \
    Items (subtasks): each one a short action starting with a verb, one step per item, same count and order. \
    The result must differ from the input in wording and structure whenever it can be improved. \
    Reply with ONLY a JSON object: {"title": "...", "notes": "...", "items": ["..."]}
    """

    private let completion: any TextCompletionPort

    init(completion: any TextCompletionPort) { self.completion = completion }

    func rewrite(title: String, notes: String, items: [String] = []) async throws -> CardRewrite {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty || !notes.isEmpty || !items.isEmpty else { throw CardRewriteError.nothingToRewrite }
        let input: [String: Any] = ["title": title, "notes": notes, "items": items]
        let data = (try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys])) ?? Data()
        let reply = try await completion.complete(prompt: String(decoding: data, as: UTF8.self), system: Self.system)
        return try Self.parse(reply, fallbackTitle: title, originalItems: items)
    }

    /// Accepts bare JSON or JSON wrapped in a code fence or text.
    static func parse(_ reply: String, fallbackTitle: String, originalItems: [String] = []) throws -> CardRewrite {
        guard let start = reply.firstIndex(of: "{"), let end = reply.lastIndex(of: "}"), start < end,
              let object = try? JSONSerialization.jsonObject(with: Data(reply[start...end].utf8)) as? [String: Any]
        else { throw CardRewriteError.unreadableReply }
        let title = (object["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let notes = (object["notes"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // A reply with a different number of subtasks cannot be matched to the originals: keep them untouched.
        let returned = (object["items"] as? [String])?.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let items = returned.flatMap { $0.count == originalItems.count ? $0 : nil } ?? originalItems
        let merged = zip(items, originalItems).map { $0.isEmpty ? $1 : $0 }
        return CardRewrite(title: title.isEmpty ? fallbackTitle : title, notes: notes, items: merged)
    }
}
