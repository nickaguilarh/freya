import AVFoundation
import Foundation
import Speech

/// Adapter: Apple's Speech framework. The microphone is only open between `start` and `stop`.
@MainActor
final class AppleSpeechRecognizer: SpeechRecognizing {
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    /// Invalidates callbacks from earlier sessions.
    private var token = 0
    /// Invalidates callbacks from an earlier attempt within the same session (the automatic retry).
    private var attempt = 0
    private var configObserver: NSObjectProtocol?

    func start(locale: Locale,
               onUpdate: @escaping (String, Bool) -> Void,
               onFailure: @escaping (DictationError) -> Void) {
        stop()
        token += 1
        let current = token

        Task { [weak self] in
            guard await Self.authorize() else { onFailure(.permissionDenied); return }
            guard let self, self.token == current else { return }
            guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(), recognizer.isAvailable else {
                onFailure(.unavailable); return
            }
            self.begin(recognizer, token: current, onUpdate: onUpdate, onFailure: onFailure)
        }
    }

    func stop() {
        token += 1
        teardown()
    }

    // MARK: -

    private func begin(_ recognizer: SFSpeechRecognizer, token current: Int, onDevice: Bool = true, retriesLeft: Int = 2,
                       onUpdate: @escaping (String, Bool) -> Void,
                       onFailure: @escaping (DictationError) -> Void) {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        // On-device first; the model may be missing or flaky, in which case the retry uses the server.
        if onDevice && recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { onFailure(.failed("no microphone found")); return }
        // The tap runs on an audio thread; appending to the request is thread-safe.
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }

        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            onFailure(.failed(error.localizedDescription)); return
        }

        self.engine = engine
        self.request = request
        // Plugging in headphones (or any change of audio device) stops the engine; start over.
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.token == current, retriesLeft > 0 else { return }
                self.teardown()
                self.begin(recognizer, token: current, onDevice: onDevice, retriesLeft: retriesLeft - 1,
                           onUpdate: onUpdate, onFailure: onFailure)
            }
        }
        attempt += 1
        let thisAttempt = attempt
        var lastText = ""
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            // Delivered on an arbitrary queue: copy out plain values, then hop to the main actor.
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let nsError = error as NSError?
            let message = error?.localizedDescription
            Task { @MainActor in
                guard let self, self.token == current, self.attempt == thisAttempt else { return }
                if let text {
                    lastText = text
                    onUpdate(text, isFinal)
                    return
                }
                guard let nsError else { return }

                if !lastText.isEmpty {
                    onUpdate(lastText, true) // the error cut it short, but we did hear something
                } else if Self.isNoSpeech(nsError) {
                    onUpdate("", true) // nobody spoke: not a failure
                } else if retriesLeft > 0, Self.isTransient(nsError) {
                    // Apple's "Retry" error: start over (up to twice), this time with the server.
                    self.teardown()
                    self.begin(recognizer, token: current, onDevice: false, retriesLeft: retriesLeft - 1,
                               onUpdate: onUpdate, onFailure: onFailure)
                } else {
                    onFailure(.failed(message ?? "recognition failed"))
                }
            }
        }
    }

    /// Stops the engine and request of the current attempt (not the token: the session goes on).
    private func teardown() {
        attempt += 1 // callbacks of the old task are ignored from now on
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        request?.endAudio()
        task?.cancel()
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        request = nil
        task = nil
    }

    /// "No speech detected" (kAFAssistantErrorDomain 1110) and similar.
    private static func isNoSpeech(_ error: NSError) -> Bool {
        error.code == 1110 || error.localizedDescription.localizedCaseInsensitiveContains("no speech")
    }

    /// "Retry" (kAFAssistantErrorDomain 203) and recognizer hiccups that a second try usually fixes.
    private static func isTransient(_ error: NSError) -> Bool {
        [203, 1101, 1107, 1700].contains(error.code) || error.localizedDescription.localizedCaseInsensitiveContains("retry")
    }

    private static func authorize() async -> Bool {
        let speech = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
        guard speech else { return false }
        return await AVCaptureDevice.requestAccess(for: .audio)
    }
}
