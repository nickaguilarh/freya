import AVFoundation
import Foundation

/// Adapter: OpenAI's text-to-speech endpoint, played with AVAudioPlayer.
@MainActor
final class OpenAISynthesizer: NSObject, SpeechSynthesizing, AVAudioPlayerDelegate {
    private let settings: AppSettings
    private let session: URLSession
    private var player: AVAudioPlayer?
    private var request: Task<Void, Never>?
    private var onFinished: (() -> Void)?

    init(settings: AppSettings, session: URLSession? = nil) {
        self.settings = settings
        self.session = session ?? OpenAICompatibleClient.makeSession()
        super.init()
    }

    func speak(_ text: String, language: String?, onFinished: @escaping () -> Void) {
        stop()
        self.onFinished = onFinished
        let config = settings.assistantConfig
        let token = settings.token()
        let features = settings.preferences.features
        let voice = features.openAIVoice
        let speed = features.voiceTuning.speed
        let style = features.openAIStyle.trimmingCharacters(in: .whitespacesAndNewlines)

        request = Task { [weak self, session] in
            do {
                let request = try OpenAIWire.makeSpeechRequest(config: config, token: token,
                                                               text: String(text.prefix(4000)), model: "gpt-4o-mini-tts", voice: voice,
                                                               instructions: style.isEmpty ? "Speak in a warm, natural conversational pace." : style)
                let (data, response) = try await OpenAICompatibleClient.dataWithRetry(session, request)
                guard (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false else {
                    throw AssistantError.badResponse
                }
                guard let self, !Task.isCancelled else { return }
                let player = try AVAudioPlayer(data: data)
                player.delegate = self
                player.enableRate = true // the speech endpoint has no speed for gpt-4o-mini-tts, so it is applied on playback
                player.rate = Float(speed)
                self.player = player
                player.play()
            } catch {
                // No audio, but the conversation goes on.
                guard let self, !Task.isCancelled else { return }
                self.finish()
            }
        }
    }

    func stop() {
        onFinished = nil
        request?.cancel()
        request = nil
        player?.stop()
        player = nil
    }

    private func finish() {
        let done = onFinished
        onFinished = nil
        player = nil
        done?()
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.finish() }
    }
}
