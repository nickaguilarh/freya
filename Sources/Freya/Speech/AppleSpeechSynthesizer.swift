import AVFoundation
import Foundation
import NaturalLanguage

/// Adapter: AVSpeechSynthesizer. Picks the voice from the setting, or from the language of the text.
@MainActor
final class AppleSpeechSynthesizer: NSObject, SpeechSynthesizing, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var onFinished: (() -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String, language: String?, onFinished: @escaping () -> Void) {
        stop()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { onFinished(); return }
        self.onFinished = onFinished

        let utterance = AVSpeechUtterance(string: text)
        let code = language.flatMap { $0.isEmpty ? nil : $0 }
            ?? NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue
        if let code { utterance.voice = AVSpeechSynthesisVoice(language: code) }
        synthesizer.speak(utterance)
    }

    func stop() {
        onFinished = nil // a stopped utterance must not look like a finished one
        synthesizer.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            let done = self.onFinished
            self.onFinished = nil
            done?()
        }
    }
}
