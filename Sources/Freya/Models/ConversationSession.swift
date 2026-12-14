import Foundation
import Observation

/// Port: speaks text aloud. The AVFoundation adapter lives outside Models.
@MainActor
protocol SpeechSynthesizing: AnyObject {
    /// Speaks `text` (in `language`, e.g. "es-ES", or detected from the text when nil) and calls
    /// `onFinished` when done. Not called if `stop()` cuts it short.
    func speak(_ text: String, language: String?, onFinished: @escaping () -> Void)
    func stop()
}

/// Use case: talk with the assistant. It listens; when the user falls silent the prompt is sent;
/// the reply is spoken; then it listens again, until the user stops the conversation.
@Observable
@MainActor
final class ConversationSession {
    enum Phase: Equatable { case idle, listening, thinking, speaking }

    private(set) var phase = Phase.idle
    private(set) var errorMessage: String?

    var isActive: Bool { phase != .idle }
    /// The user finished talking and the words are being transcribed.
    var isTranscribing: Bool { dictation.isTranscribing }
    /// What the user is saying right now (live).
    var transcript: String { dictation.transcript }

    @ObservationIgnored private let dictation: DictationSession
    @ObservationIgnored private let chat: ChatSession
    @ObservationIgnored private let speaker: SpeechSynthesizing
    @ObservationIgnored private let speaksReplies: () -> Bool
    @ObservationIgnored private let language: () -> String?
    @ObservationIgnored private let activity: VoiceActivityDetecting
    @ObservationIgnored private let bargeIn: () -> Bool
    /// Ignores callbacks that belong to a conversation that was stopped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var continuous = true
    /// Consecutive recognizer failures; a successful phrase resets it.
    @ObservationIgnored private var failures = 0
    private static let maxFailures = 2
    /// Hidden note sent with every spoken prompt so the reply sounds like conversation.
    static let voiceNote = "Conversación por voz: responde en 1–3 frases cortas, habladas, sin markdown, listas ni código, salvo que se pida detalle."

    /// While Freya speaks, talking over her cuts the audio (continuous conversations only, not push-to-talk).
    var canBargeIn: Bool { continuous && bargeIn() }

    init(dictation: DictationSession, chat: ChatSession, speaker: SpeechSynthesizing,
         speaksReplies: @escaping () -> Bool, language: @escaping () -> String?,
         activity: VoiceActivityDetecting, bargeIn: @escaping () -> Bool) {
        self.dictation = dictation
        self.chat = chat
        self.speaker = speaker
        self.speaksReplies = speaksReplies
        self.language = language
        self.activity = activity
        self.bargeIn = bargeIn

        dictation.onFinished = { [weak self] text in self?.heard(text) }
        dictation.onSilent = { [weak self] in self?.stop() }
        dictation.onError = { [weak self] error in self?.fail(error) }
    }

    func toggle() { if isActive { stop() } else { start() } }

    /// `continuous: false` is push-to-talk: it answers once and then ends, instead of listening again.
    /// Returns whether it started.
    @discardableResult
    func start(continuous: Bool = true) -> Bool {
        guard !isActive, !chat.isBusy else { return false }
        generation += 1
        errorMessage = nil
        failures = 0
        self.continuous = continuous
        listen()
        return true
    }

    /// The user is done talking (key released): send what was heard now, don't wait for silence.
    func finishUtterance() {
        guard phase == .listening else { return }
        dictation.stop()
    }

    /// Ends the conversation and releases the microphone and the speaker.
    func stop() {
        guard isActive else { return }
        generation += 1
        phase = .idle
        activity.stop()
        dictation.cancel()
        speaker.stop()
    }

    /// Cuts only the audio of the reply being spoken and goes back to listening (or ends a push-to-talk turn).
    func skipSpeech() {
        guard phase == .speaking else { return }
        activity.stop()
        speaker.stop()
        listenAgainOrEnd()
    }

    /// The chat got a full reply. Speak it, then listen again.
    func replyArrived(_ text: String) {
        guard phase == .thinking else { return }
        guard speaksReplies() else { listenAgainOrEnd(); return }
        let current = generation
        phase = .speaking
        let plain = String(MarkdownText.attributed(text).characters)
        speaker.speak(plain, language: language()) { [weak self] in
            guard let self, self.generation == current, self.phase == .speaking else { return }
            self.activity.stop()
            self.listenAgainOrEnd()
        }
        if phase == .speaking, generation == current, canBargeIn {
            activity.start { [weak self] in
                guard let self, self.generation == current, self.phase == .speaking else { return }
                self.skipSpeech()
            }
        }
    }

    // MARK: -

    private func listenAgainOrEnd() {
        if continuous { listen() } else { phase = .idle }
    }

    private func listen() {
        phase = .listening
        let id = language() ?? ""
        dictation.locale = id.isEmpty ? .current : Locale(identifier: id)
        dictation.start()
    }

    private func heard(_ text: String) {
        guard phase == .listening else { return }
        failures = 0
        phase = .thinking
        let current = generation
        Task { [weak self] in
            guard let self else { return }
            await self.chat.send(text, context: Self.voiceNote)
            // Still waiting after the send returned: the reply never came (an error).
            if self.generation == current, self.phase == .thinking { self.stop() }
        }
    }

    /// Permission problems end the conversation. Anything else (a hiccup of the recognizer, a bad
    /// connection) gets two more tries before giving up, so one glitch doesn't end a conversation.
    private func fail(_ error: DictationError) {
        let current = generation
        if error != .permissionDenied, failures < Self.maxFailures, phase == .listening {
            failures += 1
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(600))
                guard let self, self.generation == current, self.phase == .listening else { return }
                self.dictation.start()
            }
            return
        }
        errorMessage = error.localizedDescription
        generation += 1
        phase = .idle
        activity.stop()
        speaker.stop()
    }
}
