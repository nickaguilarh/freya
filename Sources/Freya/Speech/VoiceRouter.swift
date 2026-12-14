import Foundation

/// Picks the speech engine from the settings each time a dictation or a reply starts, so changing
/// the setting applies immediately.
@MainActor
final class RoutingRecognizer: SpeechRecognizing {
    private let apple: SpeechRecognizing
    private let openAI: SpeechRecognizing
    private let engine: () -> VoiceEngine
    /// Whether OpenAI can be used as a fallback (a key is set).
    private let openAIAvailable: () -> Bool
    private var current: SpeechRecognizing
    private var attempt = 0

    init(apple: SpeechRecognizing, openAI: SpeechRecognizing, engine: @escaping () -> VoiceEngine,
         openAIAvailable: @escaping () -> Bool) {
        self.apple = apple
        self.openAI = openAI
        self.engine = engine
        self.openAIAvailable = openAIAvailable
        current = apple
    }

    var detectsSilenceItself: Bool { current.detectsSilenceItself }

    func start(locale: Locale, onUpdate: @escaping (String, Bool) -> Void, onFailure: @escaping (DictationError) -> Void) {
        current.stop()
        attempt += 1
        let preferOpenAI = engine() == .openAI
        run(preferOpenAI ? openAI : apple, canFallBack: true, attempt: attempt, locale: locale,
            onUpdate: onUpdate, onFailure: onFailure)
    }

    /// If the chosen engine fails for a reason other than permissions, the other one gets a go, so a
    /// flaky recognizer doesn't end the conversation.
    private func run(_ engine: SpeechRecognizing, canFallBack: Bool, attempt id: Int, locale: Locale,
                     onUpdate: @escaping (String, Bool) -> Void, onFailure: @escaping (DictationError) -> Void) {
        current = engine
        engine.start(locale: locale, onUpdate: onUpdate, onFailure: { [weak self] error in
            guard let self, self.attempt == id else { return }
            let other = engine === self.apple ? self.openAI : self.apple
            let otherUsable = other === self.apple || self.openAIAvailable()
            if canFallBack, error != .permissionDenied, otherUsable {
                engine.stop()
                self.run(other, canFallBack: false, attempt: id, locale: locale, onUpdate: onUpdate, onFailure: onFailure)
                onUpdate("", false) // tells the session the engine changed
            } else {
                onFailure(error)
            }
        })
    }

    func stop() { attempt += 1; current.stop() }
    func finish() { current.finish() }
}

/// Picks who speaks from `speechVoice` each time a reply starts, so changing the setting applies immediately.
@MainActor
final class RoutingSynthesizer: SpeechSynthesizing {
    private let apple: SpeechSynthesizing
    private let openAI: SpeechSynthesizing
    private let kokoro: SpeechSynthesizing
    private let engine: () -> SpeechVoiceEngine
    private var current: SpeechSynthesizing

    init(apple: SpeechSynthesizing, openAI: SpeechSynthesizing, kokoro: SpeechSynthesizing,
         engine: @escaping () -> SpeechVoiceEngine) {
        self.apple = apple
        self.openAI = openAI
        self.kokoro = kokoro
        self.engine = engine
        current = apple
    }

    func speak(_ text: String, language: String?, onFinished: @escaping () -> Void) {
        current.stop()
        switch engine() {
        case .kokoro: current = kokoro
        case .openAI: current = openAI
        case .apple: current = apple
        }
        current.speak(text, language: language, onFinished: onFinished)
    }

    func stop() { current.stop() }
}
