import Foundation

/// Port: turns microphone audio into text. The Apple Speech adapter lives outside Models.
@MainActor
protocol SpeechRecognizing: AnyObject {
    /// Starts listening. `onUpdate` gets the text so far (and `true` when it is final).
    /// Both callbacks are delivered on the main actor.
    func start(locale: Locale,
               onUpdate: @escaping (String, Bool) -> Void,
               onFailure: @escaping (DictationError) -> Void)
    /// Stops listening and releases the microphone, throwing away whatever was heard.
    func stop()

    /// True for engines that record first and transcribe afterwards (a server): they detect the end
    /// of speech themselves and deliver one final result, possibly after `finish()`.
    var detectsSilenceItself: Bool { get }
    /// The user is done talking: deliver the final result now. Engines that stream partial results
    /// don't need this; their last partial is the result.
    func finish()
}

extension SpeechRecognizing {
    var detectsSilenceItself: Bool { false }
    func finish() { stop() }
}

enum DictationError: Error, LocalizedError, Equatable {
    case permissionDenied
    case unavailable
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            "Freya needs microphone and speech recognition access. Allow it in System Settings ▸ Privacy & Security."
        case .unavailable:
            "Speech recognition isn't available for this language right now."
        case .failed(let message):
            "Voice input stopped: \(message)"
        }
    }
}
