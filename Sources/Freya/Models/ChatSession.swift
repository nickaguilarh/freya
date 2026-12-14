import Foundation
import Observation

/// What the assistant is doing. Drives the status dot of the collapsed notch.
enum AssistantStatus: Equatable {
    case idle
    case thinking
    case error
}

/// What the status dot says at a glance.
enum DotState: Equatable {
    /// Nothing going on.
    case inactive
    /// The assistant is working.
    case working
    /// Something needs the user: an error, or a reply that arrived while the notch was closed.
    case attention
}

struct ChatMessage: Identifiable, Equatable {
    enum Role { case user, assistant, error }

    let id = UUID()
    let role: Role
    var text: String
    /// Sent to the model with this message but never shown (how an automation produced its answer), so
    /// follow-up questions can build on it.
    var context: String?

    init(role: Role, text: String, context: String? = nil) {
        self.role = role
        self.text = text
        self.context = context
    }
}

/// Where replies come from. Yields the reply as text chunks (one chunk when not streaming).
/// Swap the implementation without touching the views.
@MainActor
protocol AssistantPort: AnyObject {
    func reply(to history: [ChatMessage]) -> AsyncThrowingStream<String, Error>
    /// How the last reply was produced (the tools it called), for the history. Nil when it used none.
    /// Read once after a reply finishes; reading clears it.
    func takeToolContext() -> String?
}

extension AssistantPort {
    func takeToolContext() -> String? { nil }
}

/// Use case: one conversation with the assistant.
@Observable
@MainActor
final class ChatSession {
    /// Streamed text reaches the UI at most this often, so a fast stream doesn't redraw (and wake
    /// the CPU) for every token.
    static let defaultFlushInterval: Duration = .milliseconds(100)

    private(set) var messages: [ChatMessage] = []
    private(set) var status: AssistantStatus = .idle

    /// Called with the full text each time a reply finishes successfully. Independent of any view,
    /// so it fires even when the notch is collapsed.
    @ObservationIgnored var onReplyFinished: ((String) -> Void)?

    /// Called once for each user message sent and each finished assistant or error message, in
    /// transcript order. Lets a history keep a copy without watching the views.
    @ObservationIgnored var onMessageCommitted: ((ChatMessage) -> Void)?

    /// Bumped by `reset()` and `restore(_:)` so a reply still streaming for the old transcript
    /// stops touching the new one.
    @ObservationIgnored private var generation = 0

    @ObservationIgnored private let assistant: AssistantPort
    @ObservationIgnored private let flushInterval: Duration

    init(assistant: AssistantPort, flushInterval: Duration = ChatSession.defaultFlushInterval) {
        self.assistant = assistant
        self.flushInterval = flushInterval
    }

    /// A reply arrived and the user hasn't looked at the chat yet.
    private(set) var hasUnseenReply = false

    /// The chat is on screen: whatever arrived has been seen.
    func markSeen() {
        hasUnseenReply = false
        if status == .error { status = .idle }
    }

    var dotState: DotState {
        switch status {
        case .thinking: .working
        case .error: .attention
        case .idle: hasUnseenReply ? .attention : .inactive
        }
    }

    var isBusy: Bool { status == .thinking }

    /// The prompt is sent but no reply text has arrived yet. The views show "Thinking…".
    var isWaitingForReply: Bool { isBusy && messages.last?.role == .user }

    /// Replaces the transcript with a saved one. Idle afterwards; an in-flight reply is dropped.
    func restore(_ saved: [ChatMessage]) {
        generation += 1
        messages = saved
        status = .idle
        hasUnseenReply = false
    }

    /// Adds a finished assistant message that did not come from a prompt (e.g. an automation's result).
    func appendAssistantMessage(_ text: String, context: String? = nil) {
        let message = ChatMessage(role: .assistant, text: text, context: context)
        messages.append(message)
        hasUnseenReply = true
        onMessageCommitted?(message)
    }

    /// Starts an empty transcript. An in-flight reply is dropped.
    func reset() {
        restore([])
    }

    /// Sends `text` and waits for the full reply. Blank input and sends while busy are ignored.
    /// `context` is a hidden note for the model that travels with the user message (not shown in the chat).
    func send(_ text: String, context: String? = nil) async {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !isBusy else { return }

        let token = generation
        let userMessage = ChatMessage(role: .user, text: prompt, context: context)
        messages.append(userMessage)
        status = .thinking
        onMessageCommitted?(userMessage)

        let clock = ContinuousClock()
        var replyIndex: Int?
        var buffer = ""
        var lastFlush = clock.now

        func flush() {
            guard !buffer.isEmpty else { return }
            if let index = replyIndex {
                messages[index].text = buffer
            } else {
                messages.append(ChatMessage(role: .assistant, text: buffer))
                replyIndex = messages.count - 1
            }
            lastFlush = clock.now
        }

        func commitReply() {
            if let index = replyIndex {
                if messages[index].context == nil { messages[index].context = assistant.takeToolContext() }
                onMessageCommitted?(messages[index])
            }
        }

        do {
            for try await chunk in assistant.reply(to: messages) {
                guard token == generation else { return }
                buffer += chunk
                // The first chunk shows at once; later ones are coalesced.
                if replyIndex == nil || clock.now - lastFlush >= flushInterval { flush() }
            }
            guard token == generation else { return }
            flush()
            guard replyIndex != nil else { throw AssistantError.emptyReply }
            status = .idle
            hasUnseenReply = true
            commitReply()
            onReplyFinished?(buffer)
        } catch is CancellationError {
            guard token == generation else { return }
            flush()
            status = .idle
            commitReply()
        } catch {
            guard token == generation else { return }
            flush() // keep whatever arrived before the failure
            commitReply()
            let failure = ChatMessage(role: .error, text: Self.describe(error))
            messages.append(failure)
            status = .error
            onMessageCommitted?(failure)
        }
    }

    private static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? "Couldn't get a reply."
    }
}
