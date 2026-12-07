import Foundation
import Observation

/// Use case: the teleprompter's runtime state. The script and the speed live in the preferences;
/// this holds what changes while reading: editing or reading, playing or paused, and where.
@Observable
@MainActor
final class TeleprompterSession {
    /// Reading (the scrolling text) as opposed to editing the script.
    private(set) var isPrompting = false
    private(set) var isPlaying = false
    private(set) var isFinished = false
    /// Bumped to make the view jump back to the start.
    private(set) var restartCount = 0
    /// How far the text has scrolled, in points. Kept so a collapsed notch resumes where it stopped.
    private(set) var offset = 0.0

    @ObservationIgnored private let settings: AppSettings

    init(settings: AppSettings) {
        self.settings = settings
    }

    var script: String { settings.preferences.teleprompter.script }
    var canStart: Bool { !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var wordCount: Int {
        script.split { $0.isWhitespace || $0.isNewline }.count
    }

    // MARK: Transport

    func start() {
        guard canStart else { return }
        isPrompting = true
        restart()
    }

    /// Reads `script` right away (e.g. an assistant reply) in place of the saved one.
    func load(script: String) {
        settings.update { $0.teleprompter.script = script }
        start()
    }

    func togglePlay() {
        if isFinished { restart() } else { isPlaying.toggle() }
    }

    func restart() {
        offset = 0
        isFinished = false
        isPlaying = true
        restartCount += 1
    }

    /// Back to the editor.
    func edit() {
        isPrompting = false
        isPlaying = false
    }

    // MARK: Reported by the view

    func record(offset: Double) { self.offset = max(offset, 0) }

    func finish() {
        isFinished = true
        isPlaying = false
    }

    /// The notch collapsed: stop scrolling but remember the place.
    func pauseBecauseHidden() { isPlaying = false }

    // MARK: Speed

    func changeSpeed(by steps: Int) {
        settings.update {
            let next = $0.teleprompter.speed + Double(steps) * TeleprompterConfig.speedStep
            $0.teleprompter.speed = next.clamped(to: TeleprompterConfig.speedRange)
        }
    }
}
