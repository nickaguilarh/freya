import Foundation

/// Modifier key that, held down, talks to Freya from anywhere.
enum PushToTalkKey: String, Codable, CaseIterable {
    case off, rightOption, rightCommand

    /// Virtual key code of the physical key (the left and right keys differ).
    var keyCode: UInt16? {
        switch self {
        case .off: nil
        case .rightOption: 61
        case .rightCommand: 54
        }
    }
}

/// Turns the stream of "modifier flags changed" events into press and release edges of one key.
struct PushToTalkDetector {
    var key: PushToTalkKey {
        didSet { if key != oldValue { isDown = false } }
    }
    private var isDown = false

    init(key: PushToTalkKey) { self.key = key }

    /// `true` when the key went down, `false` when it came up, nil for other keys.
    /// `flagIsSet` tells whether the key's modifier is in the event's flags.
    mutating func handle(keyCode: UInt16, flagIsSet: Bool) -> Bool? {
        guard keyCode == key.keyCode else { return nil }
        if isDown {
            isDown = false
            return false
        }
        guard flagIsSet else { return nil }
        isDown = true
        return true
    }
}

/// Use case: hold the key to talk. After a short hold (so a quick tap in a shortcut such as
/// right-Command + C doesn't trigger it) the notch opens and listens; releasing sends what was said.
@MainActor
final class PushToTalk {
    private let conversation: ConversationSession
    private let activate: () -> Void
    private let holdDelay: Duration
    private var pending: Task<Void, Never>?
    private var started = false

    /// `activate` opens the notch on the chat.
    init(conversation: ConversationSession, holdDelay: Duration = .milliseconds(200), activate: @escaping () -> Void) {
        self.conversation = conversation
        self.holdDelay = holdDelay
        self.activate = activate
    }

    func keyChanged(isDown: Bool) {
        if isDown {
            pending?.cancel()
            pending = Task { [weak self] in
                guard let self else { return }
                try? await Task.sleep(for: self.holdDelay)
                guard !Task.isCancelled else { return }
                self.activate()
                self.started = self.conversation.start(continuous: false)
            }
        } else {
            pending?.cancel()
            pending = nil
            guard started else { return }
            started = false
            conversation.finishUtterance()
        }
    }
}
