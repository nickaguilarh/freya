import AVFoundation
import Foundation
import NaturalLanguage

/// Adapter: AVSpeechSynthesizer. Picks the voice from the setting, or from the language of the text.
@MainActor
final class AppleSpeechSynthesizer: NSObject, SpeechSynthesizing, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var onFinished: (() -> Void)?
    private let tuning: () -> VoiceTuning

    init(tuning: @escaping () -> VoiceTuning = { VoiceTuning() }) {
        self.tuning = tuning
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
        if let code { utterance.voice = Self.bestVoice(for: code) }
        let tuned = tuning()
        utterance.rate = min(max(AVSpeechUtteranceDefaultSpeechRate * Float(tuned.speed), AVSpeechUtteranceMinimumSpeechRate),
                             AVSpeechUtteranceMaximumSpeechRate)
        utterance.pitchMultiplier = tuned.pitchMultiplier
        synthesizer.speak(utterance)
    }

    /// The installed female voice of the highest quality for the language, or the system default for it.
    static func bestVoice(for language: String) -> AVSpeechSynthesisVoice? {
        let base = language.split(separator: "-").first.map(String.init)?.lowercased() ?? language.lowercased()
        let sameLanguage = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.lowercased().hasPrefix(base)
        }
        // Prefer the exact locale (es-MX over es-ES) when it has a voice, then the best quality.
        let exact = sameLanguage.filter { $0.language.caseInsensitiveCompare(language) == .orderedSame }
        let pool = exact.isEmpty ? sameLanguage : exact
        let female = pool.filter { $0.gender == .female }
        return (female.isEmpty ? pool : female).max { $0.quality.rawValue < $1.quality.rawValue }
            ?? AVSpeechSynthesisVoice(language: language)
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
