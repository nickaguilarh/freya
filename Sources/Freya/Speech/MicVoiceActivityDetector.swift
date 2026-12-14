import AVFoundation
import Foundation

/// Adapter: opens the microphone with voice processing (echo cancellation, so Freya's own voice is not
/// heard as the user) and calls `onSpeech` once the level stays above a threshold for ~250 ms.
/// The microphone is open only between `start` and `stop`.
@MainActor
final class MicVoiceActivityDetector: VoiceActivityDetecting {
    private var engine: AVAudioEngine?
    private var token = 0

    /// RMS (0...1) the input must exceed. Echo cancellation leaves little of Freya's voice, so speech is clearly above it.
    private let threshold: Float
    private let sustained: TimeInterval

    init(threshold: Float = 0.05, sustained: TimeInterval = 0.25) {
        self.threshold = threshold
        self.sustained = sustained
    }

    func start(onSpeech: @escaping () -> Void) {
        stop()
        token += 1
        let current = token
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }

        let engine = AVAudioEngine()
        let input = engine.inputNode
        // Must be set before the engine starts. If it fails there is no echo cancellation: stay off, don't self-trigger.
        do { try input.setVoiceProcessingEnabled(true) } catch { return }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { return }

        let threshold = threshold, sustained = sustained
        let state = SpeechRun()
        // The tap runs on an audio thread; only the plain `state` is touched there.
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            let seconds = Double(buffer.frameLength) / format.sampleRate
            guard state.add(level: Self.rms(buffer), seconds: seconds, threshold: threshold, sustained: sustained) else { return }
            Task { @MainActor in
                guard let self, self.token == current else { return }
                self.stop()
                onSpeech()
            }
        }
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            return
        }
        self.engine = engine
    }

    func stop() {
        token += 1
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
    }

    private nonisolated static func rms(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<Int(buffer.frameLength) { sum += data[i] * data[i] }
        return (sum / Float(buffer.frameLength)).squareRoot()
    }
}

/// Counts how long the level has stayed above the threshold. Used only from the audio thread.
private final class SpeechRun: @unchecked Sendable {
    private var loud: TimeInterval = 0
    private var fired = false

    func add(level: Float, seconds: TimeInterval, threshold: Float, sustained: TimeInterval) -> Bool {
        guard !fired else { return false }
        loud = level > threshold ? loud + seconds : 0
        if loud >= sustained { fired = true; return true }
        return false
    }
}
