import AVFoundation
import FluidAudio
import Foundation
import NaturalLanguage
import Observation

/// Adapter: Kokoro-82M through FluidAudio (Core ML, runs on this Mac). The model is downloaded once, on request
/// (Settings ▸ Voice) and loaded lazily; until it is ready, or if it fails, replies go to `fallback` so the
/// conversation never goes silent. Sentences are synthesized as a stream and played as they arrive.
@Observable
@MainActor
final class KokoroSynthesizer: SpeechSynthesizing, VoiceModelStatus {
    private(set) var state: VoiceModelState

    @ObservationIgnored private let fallback: SpeechSynthesizing
    @ObservationIgnored private let chosenVoice: () -> String
    @ObservationIgnored private let tuning: () -> VoiceTuning
    @ObservationIgnored private let timePitch = AVAudioUnitTimePitch()
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let engine = KokoroModels()
    @ObservationIgnored private let audio = AVAudioEngine()
    @ObservationIgnored private let player = AVAudioPlayerNode()
    @ObservationIgnored private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000,
                                                           channels: 1, interleaved: false)!
    @ObservationIgnored private var attached = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var onFinished: (() -> Void)?
    @ObservationIgnored private var pending = 0
    @ObservationIgnored private var streamEnded = false

    private static let downloadedKey = "freya.kokoro.downloaded"

    /// - Parameter voice: the Kokoro voice setting; empty means automatic by language.
    init(fallback: SpeechSynthesizing, voice: @escaping () -> String, tuning: @escaping () -> VoiceTuning = { VoiceTuning() },
         defaults: UserDefaults = .standard) {
        self.fallback = fallback
        chosenVoice = voice
        self.tuning = tuning
        self.defaults = defaults
        // FluidAudio can't tell us whether the files are on disk, so remember that a download finished.
        state = defaults.bool(forKey: Self.downloadedKey) ? .ready : .notDownloaded
    }

    // MARK: Model status

    func download() {
        guard !state.isDownloading, state != .ready else { return }
        state = .downloading(progress: 0)
        // FluidAudio reports no progress for the ANE-v3 files (they are fetched inside `initialize()`), so the
        // figure is the size of its cache folder against the expected size. It only runs during this download.
        let meter = Task { [weak self] in
            while !Task.isCancelled {
                let bytes = await Task.detached { Self.bytesOnDisk() }.value
                self?.report(bytes: bytes)
                try? await Task.sleep(for: .seconds(1))
            }
        }
        Task { [weak self, engine] in
            defer { meter.cancel() }
            do {
                for variant in KokoroModels.variants { _ = try await engine.manager(for: variant) }
                self?.defaults.set(true, forKey: Self.downloadedKey)
                self?.state = .ready
            } catch {
                self?.state = .failed(error.localizedDescription)
            }
        }
    }

    /// Approximate total download in bytes: the legacy bundle plus the ANE-v3 files (about 700 MB with the folded
    /// generator on macOS 27, about 425 MB before it), from FluidAudio's docs.
    private static let expectedBytes: Int64 = {
        let macOS27 = OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)
        let v3: Int64 = ProcessInfo.processInfo.isOperatingSystemAtLeast(macOS27) ? 700 : 425
        return (81 + v3) * 1_000_000
    }()

    /// FluidAudio's cache for this model (`~/.cache/fluidaudio/Models/kokoro-82m-coreml`).
    private nonisolated static func bytesOnDisk() -> Int64 {
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/fluidaudio/Models/kokoro-82m-coreml")
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey]
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in files {
            total += Int64((try? url.resourceValues(forKeys: Set(keys)).totalFileAllocatedSize) ?? 0)
        }
        return total
    }

    /// Past the expected size the files are being compiled, which has no figure.
    private func report(bytes: Int64) {
        guard state.isDownloading else { return }
        let fraction = Double(bytes) / Double(Self.expectedBytes)
        state = .downloading(progress: fraction < 0.99 ? fraction : nil)
    }

    // MARK: SpeechSynthesizing

    func speak(_ text: String, language: String?, onFinished: @escaping () -> Void) {
        stop()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { onFinished(); return }
        guard state == .ready else {
            // Never start a large download behind the user's back; Settings ▸ Voice does that.
            fallback.speak(text, language: language, onFinished: onFinished)
            return
        }
        self.onFinished = onFinished
        let id = generation
        let code = language.flatMap { $0.isEmpty ? nil : $0 } ?? NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue
        let voice = KokoroVoices.resolve(chosen: chosenVoice(), language: code)
        let tuned = tuning()
        timePitch.pitch = tuned.pitchCents
        let variant: KokoroAneVariant = KokoroVoices.isSpanish(voice) ? .spanish : .english
        // FluidAudio's own text normalization is off (it clashes with libsql), so numbers and abbreviations are read here.
        let spoken = SpeechTextNormalizer.normalize(text, language: KokoroVoices.isSpanish(voice) ? "es" : "en")

        task = Task { [weak self, engine] in
            var played = false
            do {
                let manager = try await engine.manager(for: variant)
                for try await chunk in manager.synthesizeStreaming(text: spoken, voice: voice, speed: Float(tuned.speed)) {
                    guard let self, self.generation == id, !Task.isCancelled else { return }
                    played = self.enqueue(chunk.samples) || played
                }
                guard let self, self.generation == id else { return }
                self.streamEnded = true
                if !played { self.finish() } else { self.finishIfDrained() }
            } catch {
                guard let self, self.generation == id, !Task.isCancelled else { return }
                if played {
                    self.streamEnded = true
                    self.finishIfDrained()
                } else {
                    self.state = .failed(error.localizedDescription)
                    self.fallBack(text, language: language)
                }
            }
        }
    }

    func stop() {
        generation += 1
        task?.cancel()
        task = nil
        onFinished = nil // a stopped reply must not look like a finished one
        pending = 0
        streamEnded = false
        if attached {
            player.stop()
            audio.stop()
        }
        fallback.stop()
    }

    // MARK: Playback

    private func fallBack(_ text: String, language: String?) {
        let done = onFinished
        onFinished = nil
        fallback.speak(text, language: language, onFinished: done ?? {})
    }

    /// Schedules a chunk of 24 kHz mono samples. Returns false if nothing could be played.
    private func enqueue(_ samples: [Float]) -> Bool {
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return false }
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        guard prepareAudio() else { return false }
        pending += 1
        let id = generation
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                self.pending -= 1
                self.finishIfDrained()
            }
        }
        if !player.isPlaying { player.play() }
        return true
    }

    private func prepareAudio() -> Bool {
        if !attached {
            audio.attach(player)
            audio.attach(timePitch)
            audio.connect(player, to: timePitch, format: format)
            audio.connect(timePitch, to: audio.mainMixerNode, format: format)
            attached = true
        }
        if !audio.isRunning {
            audio.prepare()
            do { try audio.start() } catch { return false }
        }
        return true
    }

    private func finishIfDrained() {
        guard streamEnded, pending <= 0 else { return }
        finish()
    }

    private func finish() {
        let done = onFinished
        onFinished = nil
        task = nil
        streamEnded = false
        if attached { player.stop(); audio.stop() }
        done?()
    }
}

/// Loads the Kokoro models off the main actor, one manager per language variant, once each. `initialize()` downloads
/// the files if they are missing, then compiles them (slow the first time).
private actor KokoroModels {
    static let variants: [KokoroAneVariant] = [.spanish, .english]
    private var loading: [KokoroAneVariant: Task<KokoroAneManager, Error>] = [:]

    func manager(for variant: KokoroAneVariant) async throws -> KokoroAneManager {
        if let existing = loading[variant] { return try await existing.value }
        let task = Task {
            let manager = KokoroAneManager(variant: variant, version: .v3)
            try await manager.initialize()
            return manager
        }
        loading[variant] = task
        do { return try await task.value } catch {
            loading[variant] = nil // a failed load can be retried
            throw error
        }
    }
}
