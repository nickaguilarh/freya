import AVFoundation
import Foundation

/// Adapter: records the microphone, detects the end of the phrase by its loudness, and has OpenAI's
/// transcription endpoint turn it into text. Nothing is kept on disk after the request.
@MainActor
final class OpenAIRecognizer: SpeechRecognizing {
    private let settings: AppSettings
    private let session: URLSession

    private var recorder: AVAudioRecorder?
    private var fileURL: URL?
    private var meter: Timer?
    private var upload: Task<Void, Never>?
    private var token = 0

    // Loudness thresholds (dBFS) and timings.
    private let speechLevel: Float = -38
    private var silenceAfterSpeech: TimeInterval { settings.preferences.features.dictationPause }
    private let noSpeechTimeout: TimeInterval = 8
    private let maxDuration: TimeInterval = 60

    private var onUpdate: ((String, Bool) -> Void)?
    private var onFailure: ((DictationError) -> Void)?

    var detectsSilenceItself: Bool { true }

    init(settings: AppSettings, session: URLSession? = nil) {
        self.settings = settings
        self.session = session ?? OpenAICompatibleClient.makeSession()
    }

    func start(locale: Locale,
               onUpdate: @escaping (String, Bool) -> Void,
               onFailure: @escaping (DictationError) -> Void) {
        stop()
        token += 1
        let current = token
        self.onUpdate = onUpdate
        self.onFailure = onFailure

        Task { [weak self] in
            guard await AVCaptureDevice.requestAccess(for: .audio) else { onFailure(.permissionDenied); return }
            guard let self, self.token == current else { return }
            self.beginRecording(onFailure: onFailure)
        }
    }

    /// Abort: stop recording and drop the audio and any request in flight.
    func stop() {
        token += 1
        meter?.invalidate()
        meter = nil
        recorder?.stop()
        recorder = nil
        upload?.cancel()
        upload = nil
        removeFile()
    }

    /// The user is done: end the recording and send it.
    func finish() { finishRecording() }

    // MARK: -

    private func beginRecording(onFailure: (DictationError) -> Void) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("freya-\(UUID().uuidString).wav")
        let format: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
        ]
        do {
            let recorder = try AVAudioRecorder(url: url, settings: format)
            recorder.isMeteringEnabled = true
            guard recorder.record() else { onFailure(.failed("couldn't start recording")); return }
            self.recorder = recorder
            self.fileURL = url
        } catch {
            onFailure(.failed(error.localizedDescription)); return
        }

        let startedAt = Date()
        var lastLoud = startedAt
        var heardSpeech = false
        // 10 Hz while recording only; the timer is gone as soon as the phrase ends.
        meter = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let recorder = self.recorder else { return }
                recorder.updateMeters()
                let now = Date()
                if recorder.averagePower(forChannel: 0) > self.speechLevel {
                    heardSpeech = true
                    lastLoud = now
                }
                if heardSpeech, now.timeIntervalSince(lastLoud) > self.silenceAfterSpeech {
                    self.finishRecording()
                } else if !heardSpeech, now.timeIntervalSince(startedAt) > self.noSpeechTimeout {
                    self.endWithoutSpeech()
                } else if now.timeIntervalSince(startedAt) > self.maxDuration {
                    self.finishRecording()
                }
            }
        }
    }

    private func endWithoutSpeech() {
        let report = onUpdate
        stop()
        report?("", true)
    }

    private func finishRecording() {
        guard let recorder, let url = fileURL else { return }
        meter?.invalidate()
        meter = nil
        recorder.stop()
        self.recorder = nil
        let current = token
        let config = settings.assistantConfig
        let tokenValue = settings.token()
        let report = onUpdate, fail = onFailure

        upload = Task { [weak self, session] in
            defer { try? FileManager.default.removeItem(at: url) }
            do {
                let audio = try Data(contentsOf: url)
                let request = try OpenAIWire.makeTranscriptionRequest(config: config, token: tokenValue,
                                                                      audio: audio, model: "whisper-1")
                let (data, response) = try await OpenAICompatibleClient.dataWithRetry(session, request)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    throw OpenAIWire.httpError(status: http.statusCode, body: data)
                }
                let text = try OpenAIWire.parseTranscription(data)
                guard let self, self.token == current else { return }
                report?(text, true)
            } catch is CancellationError {
                return
            } catch let urlError as URLError where urlError.code == .cancelled {
                return
            } catch {
                guard let self, self.token == current else { return }
                fail?(.failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
            }
        }
        fileURL = nil
    }

    private func removeFile() {
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
        fileURL = nil
    }
}
