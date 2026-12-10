import Foundation
import Observation

/// Use case: dictate a prompt. Listening ends when the user stops it, after a silence, or when the
/// recognizer says the text is final; then `onFinished` receives the text.
@Observable
@MainActor
final class DictationSession {
    private(set) var isListening = false
    /// The recording ended and the server is still turning it into text.
    private(set) var isTranscribing = false
    /// Text recognized so far in the current dictation.
    private(set) var transcript = ""
    private(set) var errorMessage: String?

    /// Called once per dictation with the non-empty final text.
    @ObservationIgnored var onFinished: ((String) -> Void)?
    /// Called when listening ended on its own without hearing anything (nobody spoke).
    @ObservationIgnored var onSilent: (() -> Void)?
    /// Called when the recognizer failed (no permission, no microphone…).
    @ObservationIgnored var onError: ((DictationError) -> Void)?

    @ObservationIgnored private let recognizer: SpeechRecognizing
    @ObservationIgnored private let silenceTimeout: TimeInterval
    /// Overrides `silenceTimeout` when set; read every time, so a change in Settings applies to the next phrase.
    @ObservationIgnored private let pause: (() -> TimeInterval)?
    /// How long to wait for the first words before giving up.
    @ObservationIgnored private let noSpeechTimeout: TimeInterval
    /// Language to recognize; the UI sets it from Settings before each dictation.
    @ObservationIgnored var locale: Locale
    /// One-shot, restarted on every update. Nothing runs while the user is silent or idle.
    @ObservationIgnored private var silenceTask: Task<Void, Never>?
    /// Ignores callbacks from a dictation that already ended.
    @ObservationIgnored private var generation = 0

    init(recognizer: SpeechRecognizing, silenceTimeout: TimeInterval = 1.8, noSpeechTimeout: TimeInterval = 8, pause: (() -> TimeInterval)? = nil,
         locale: Locale = .current) {
        self.pause = pause
        self.noSpeechTimeout = noSpeechTimeout
        self.recognizer = recognizer
        self.silenceTimeout = silenceTimeout
        self.locale = locale
    }

    func toggle() { isListening ? stop() : start() }

    func start() {
        guard !isListening else { return }
        generation += 1
        let current = generation
        isListening = true
        transcript = ""
        errorMessage = nil
        recognizer.start(locale: locale,
                         onUpdate: { [weak self] text, isFinal in self?.received(text, isFinal: isFinal, generation: current) },
                         onFailure: { [weak self] error in self?.failed(error, generation: current) })
        if !recognizer.detectsSilenceItself { restartSilenceTimer(after: noSpeechTimeout) }
    }

    /// Ends the dictation and delivers what was heard.
    func stop() {
        guard isListening else { return }
        if recognizer.detectsSilenceItself {
            // The server still has to transcribe; its answer arrives in `received`.
            isListening = false
            isTranscribing = true
            // A server that never answers must not leave the user waiting forever.
            silenceTask?.cancel()
            let current = generation
            silenceTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(25))
                guard !Task.isCancelled else { return }
                self?.failed(.failed("the transcription timed out"), generation: current)
            }
            recognizer.finish()
            return
        }
        finishListening()
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { onSilent?() } else { onFinished?(text) }
    }

    /// Ends the dictation and discards the text.
    func cancel() {
        guard isListening || isTranscribing else { return }
        finishListening()
        transcript = ""
    }

    // MARK: -

    private func received(_ text: String, isFinal: Bool, generation: Int) {
        guard generation == self.generation, isListening || isTranscribing else { return }
        transcript = text
        if isFinal {
            finishListening()
            let heard = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if heard.isEmpty { onSilent?() } else { onFinished?(heard) }
        } else if recognizer.detectsSilenceItself {
            silenceTask?.cancel() // the engine decides when the phrase ends (also after a fallback)
        } else {
            restartSilenceTimer()
        }
    }

    private func failed(_ error: DictationError, generation: Int) {
        guard generation == self.generation, isListening || isTranscribing else { return }
        finishListening()
        errorMessage = error.localizedDescription
        onError?(error)
    }

    private func finishListening() {
        silenceTask?.cancel()
        silenceTask = nil
        isListening = false
        isTranscribing = false
        generation += 1
        recognizer.stop()
    }

    private func restartSilenceTimer(after delay: TimeInterval? = nil) {
        silenceTask?.cancel()
        let delay = delay ?? pause?() ?? silenceTimeout
        silenceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.stop()
        }
    }
}
