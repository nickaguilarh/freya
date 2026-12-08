import Foundation
import Observation

/// Use case: the teleprompter's runtime state. The script and the speed live in the preferences;
/// this holds what changes while reading: editing or reading, playing or paused, and where.
@Observable
@MainActor
final class TeleprompterSession {
    /// Reading (the scrolling text) as opposed to editing the script.
    private(set) var isPrompting = false
    /// Scrolling right now.
    private(set) var isPlaying = false
    /// Start was requested and the start delay is still running; the text has not begun to move.
    private(set) var isWaiting = false
    private(set) var isFinished = false
    /// Bumped to make the view jump back to the start.
    private(set) var restartCount = 0
    /// How far the text has scrolled, in points. Kept so a collapsed notch resumes where it stopped.
    private(set) var offset = 0.0

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let scheduler: SchedulerPort
    @ObservationIgnored private var cancelDelay: (() -> Void)?

    init(settings: AppSettings, scheduler: SchedulerPort? = nil) {
        self.settings = settings
        self.scheduler = scheduler ?? SleepScheduler()
    }

    /// Reading or about to read (the delay is running): what the play/pause button reflects.
    var isRunning: Bool { isPlaying || isWaiting }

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
        if isFinished {
            restart()
        } else if isRunning {
            halt()
        } else {
            begin()
        }
    }

    func restart() {
        offset = 0
        isFinished = false
        restartCount += 1
        halt()
        begin()
    }

    /// Back to the editor.
    func edit() {
        isPrompting = false
        halt()
    }

    /// Starts scrolling now, or after the configured delay (one scheduled one-shot, no ticking).
    private func begin() {
        cancelDelay?()
        cancelDelay = nil
        let delay = settings.preferences.teleprompter.startDelay
        guard delay > 0 else {
            isPlaying = true
            return
        }
        isWaiting = true
        cancelDelay = scheduler.schedule(after: .seconds(delay)) { [weak self] in self?.delayElapsed() }
    }

    private func delayElapsed() {
        guard isWaiting else { return }
        cancelDelay = nil
        isWaiting = false
        isPlaying = true
    }

    /// Stops scrolling and cancels a pending start.
    private func halt() {
        cancelDelay?()
        cancelDelay = nil
        isWaiting = false
        isPlaying = false
    }

    // MARK: Reported by the view

    func record(offset: Double) { self.offset = max(offset, 0) }

    func finish() {
        isFinished = true
        halt()
    }

    /// The notch collapsed: stop scrolling but remember the place.
    func pauseBecauseHidden() { halt() }

    // MARK: Speed

    func changeSpeed(by steps: Int) {
        settings.update {
            let next = $0.teleprompter.speed + Double(steps) * TeleprompterConfig.speedStep
            $0.teleprompter.speed = next.clamped(to: TeleprompterConfig.speedRange)
        }
    }
}

/// Default scheduler for the start delay: a single `Task.sleep`, cancelled on pause. (`AppDelegate`
/// may inject the shared `TaskScheduler` instead.)
@MainActor
final class SleepScheduler: SchedulerPort {
    func schedule(after delay: Duration, _ work: @escaping @MainActor () -> Void) -> () -> Void {
        let task = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            work()
        }
        return { task.cancel() }
    }
}

/// Pure geometry of the fixed reading line. The current line sits at the vertical centre of the
/// viewport and the text scrolls under it; offset 0 puts the first line there.
enum TeleprompterGeometry {
    /// Blank space above the first line so that its centre is at the viewport centre.
    static func topPadding(viewportHeight: Double, lineHeight: Double) -> Double {
        max(viewportHeight / 2 - lineHeight / 2, 0)
    }

    /// The largest scroll offset: the last line is on the reading line.
    static func maxOffset(contentHeight: Double, lineHeight: Double) -> Double {
        max(contentHeight - lineHeight, 0)
    }

    /// Distance from the top of the viewport to the centre of the reading line.
    static func readingLineY(viewportHeight: Double) -> Double { viewportHeight / 2 }

    /// Zero-based index of the line on the reading line for a scroll offset.
    static func lineIndex(atOffset offset: Double, lineHeight: Double) -> Int {
        guard lineHeight > 0 else { return 0 }
        return max(Int((max(offset, 0) / lineHeight).rounded()), 0)
    }
}
