import Foundation

/// Port: tells when the user starts talking while Freya is speaking (barge-in). The microphone adapter
/// lives outside Models. It only runs between `start` and `stop`.
@MainActor
protocol VoiceActivityDetecting: AnyObject {
    /// Starts listening. `onSpeech` is called once, when the user has been talking for a moment; the detector
    /// stops itself before calling it. Not called after `stop()`.
    func start(onSpeech: @escaping () -> Void)
    func stop()
}

/// In-memory fake for tests and `--debug-*` runs: nothing is heard until `trigger()` is called.
@MainActor
final class InMemoryVoiceActivity: VoiceActivityDetecting {
    private(set) var isRunning = false
    private(set) var starts = 0
    private(set) var stops = 0
    private var onSpeech: (() -> Void)?

    func start(onSpeech: @escaping () -> Void) {
        starts += 1
        isRunning = true
        self.onSpeech = onSpeech
    }

    func stop() {
        stops += 1
        isRunning = false
        onSpeech = nil
    }

    /// Simulates the user speaking. Does nothing when the detector is not running.
    func trigger() {
        guard isRunning, let callback = onSpeech else { return }
        isRunning = false
        onSpeech = nil
        callback()
    }
}
