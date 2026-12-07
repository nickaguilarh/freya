import XCTest

// MARK: - Fakes

@MainActor
private final class FakePanel: PanelPort {
    var isPointerInside = true
    private(set) var frames: [CGRect] = []
    private(set) var madeKeyCount = 0
    private(set) var resignedKeyCount = 0

    func setFrame(_ frame: CGRect) { frames.append(frame) }
    func makeKey() { madeKeyCount += 1 }
    func resignKey() { resignedKeyCount += 1 }
}

@MainActor
private final class FakeMonitors: DismissalMonitorPort {
    private(set) var isRunning = false
    private var onDismiss: (@MainActor (DismissReason) -> Void)?

    func start(onDismiss: @escaping @MainActor (DismissReason) -> Void) {
        isRunning = true
        self.onDismiss = onDismiss
    }
    func stop() { isRunning = false }
    /// Simulates a click outside (default) or Escape.
    func dismiss(_ reason: DismissReason = .outsideClick) { onDismiss?(reason) }
}

/// Manual clock: nothing runs until the test fires it.
@MainActor
private final class FakeScheduler: SchedulerPort {
    struct Job { let delay: Duration; let work: @MainActor () -> Void; var cancelled = false }
    private(set) var jobs: [Job] = []

    func schedule(after delay: Duration, _ work: @escaping @MainActor () -> Void) -> () -> Void {
        jobs.append(Job(delay: delay, work: work))
        let index = jobs.count - 1
        return { [weak self] in self?.jobs[index].cancelled = true }
    }

    var pendingDelays: [Duration] { jobs.filter { !$0.cancelled }.map(\.delay) }

    /// Fires the oldest job that is still pending.
    func fireNext() {
        guard let index = jobs.firstIndex(where: { !$0.cancelled }) else { return }
        jobs[index].cancelled = true
        jobs[index].work()
    }
}

// MARK: - Tests

@MainActor
final class NotchInteractorTests: XCTestCase {
    private let metrics = ScreenMetrics(
        frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        safeAreaTop: 32,
        auxiliaryTopLeftArea: CGRect(x: 0, y: 950, width: 656, height: 32),
        auxiliaryTopRightArea: CGRect(x: 856, y: 950, width: 656, height: 32)
    )

    private var state: NotchState!
    private var panel: FakePanel!
    private var monitors: FakeMonitors!
    private var scheduler: FakeScheduler!
    private var interactor: NotchInteractor!

    override func setUp() {
        state = NotchState(geometry: NotchGeometry(metrics: metrics))
        panel = FakePanel()
        monitors = FakeMonitors()
        scheduler = FakeScheduler()
        interactor = NotchInteractor(state: state, panel: panel, monitors: monitors, scheduler: scheduler)
    }

    func testHoverExpandsOnlyAfterTheDebounce() {
        interactor.hoverChanged(true)
        XCTAssertFalse(state.isExpanded)
        XCTAssertEqual(scheduler.pendingDelays, [state.behavior.hoverDebounce])

        scheduler.fireNext()
        XCTAssertTrue(state.isExpanded)
    }

    func testExpandingGrowsThePanelTakesKeyAndStartsMonitors() {
        interactor.click()

        XCTAssertEqual(panel.frames.last?.size, state.expandedSize)
        XCTAssertEqual(panel.frames.last?.maxY, 982, "panel must stay flush with the top")
        XCTAssertEqual(panel.madeKeyCount, 1)
        XCTAssertTrue(monitors.isRunning)
    }

    func testOutsideClickOrEscapeCollapses() {
        interactor.click()
        monitors.dismiss()

        XCTAssertFalse(state.isExpanded)
        XCTAssertFalse(monitors.isRunning)
    }

    func testPanelShrinksOnlyAfterTheCollapseAnimation() {
        interactor.click()
        let expandedFrames = panel.frames.count
        interactor.collapse()
        XCTAssertEqual(panel.frames.count, expandedFrames, "must not shrink while animating")

        scheduler.fireNext()
        XCTAssertEqual(panel.frames.last?.size, state.geometry.collapsedSize)
    }

    func testPointerLeavingCollapsesAfterTheDelay() {
        interactor.click()
        interactor.hoverChanged(false)
        XCTAssertEqual(scheduler.pendingDelays, [state.behavior.autoCollapseDelay])

        scheduler.fireNext()
        XCTAssertFalse(state.isExpanded)
    }

    func testPointerComingBackKeepsItOpen() {
        interactor.click()
        interactor.hoverChanged(false)
        interactor.hoverChanged(true)

        XCTAssertTrue(scheduler.pendingDelays.isEmpty)
        XCTAssertTrue(state.isExpanded)
    }

    func testProgrammaticExpandWithPointerOutsideAutoCollapses() {
        panel.isPointerInside = false
        interactor.expand()
        XCTAssertEqual(scheduler.pendingDelays, [state.behavior.autoCollapseDelay])
    }

    func testScreenChangeRepositionsThePanel() {
        interactor.screenChanged(ScreenMetrics(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                               safeAreaTop: 0,
                                               auxiliaryTopLeftArea: nil,
                                               auxiliaryTopRightArea: nil))

        XCTAssertEqual(state.geometry.notchSize, NotchGeometry.fallbackSize)
        XCTAssertEqual(panel.frames.last?.midX, 960)
        XCTAssertEqual(panel.frames.last?.maxY, 1080)
    }

    func testBusyModuleKeepsTheNotchOpenUntilItIsDone() {
        interactor.click()
        interactor.setInteraction(.active)
        interactor.hoverChanged(false)
        XCTAssertTrue(scheduler.pendingDelays.isEmpty, "no countdown while a module is in use")

        interactor.setInteraction(.none)
        XCTAssertEqual(scheduler.pendingDelays, [state.behavior.autoCollapseDelay])
    }

    func testCollapsingGivesTheKeyboardBack() {
        interactor.click()
        interactor.collapse()
        XCTAssertEqual(panel.resignedKeyCount, 1)
    }

    func testApplyingPreferencesResizesAnExpandedPanelLive() {
        interactor.click()
        var preferences = Preferences()
        preferences.personalization.panelSize = .large
        interactor.apply(preferences)

        XCTAssertEqual(state.expandedSize, CGSize(width: 520, height: 320))
        XCTAssertEqual(panel.frames.last?.size, CGSize(width: 520, height: 320))
        XCTAssertEqual(panel.frames.last?.maxY, 982, "still flush with the top")
    }

    func testDisablingAutoCollapseCancelsAPendingCountdown() {
        interactor.click()
        interactor.hoverChanged(false)
        XCTAssertEqual(scheduler.pendingDelays.count, 1)

        var preferences = Preferences()
        preferences.features.autoCollapse = false
        interactor.apply(preferences)
        XCTAssertTrue(scheduler.pendingDelays.isEmpty)
    }

    func testHoverDoesNothingWhenTheFlagIsOff() {
        var preferences = Preferences()
        preferences.features.hoverToExpand = false
        interactor.apply(preferences)

        interactor.hoverChanged(true)
        XCTAssertTrue(scheduler.pendingDelays.isEmpty)
        interactor.click()
        XCTAssertTrue(state.isExpanded, "a click still expands")
    }

    // MARK: Modes and pinning

    func testPinnedNotchIgnoresOutsideClicksButNotEscape() {
        interactor.click()
        interactor.setInteraction(.pinned)

        monitors.dismiss(.outsideClick)
        XCTAssertTrue(state.isExpanded)

        monitors.dismiss(.escape)
        XCTAssertFalse(state.isExpanded)
    }

    func testSelectingAModeSwitchesTheModule() {
        interactor.click()
        interactor.selectMode(.teleprompter)
        XCTAssertEqual(state.mode, .teleprompter)
    }

    func testSwitchingModeReleasesAPin() {
        interactor.click()
        interactor.setInteraction(.pinned)
        interactor.selectMode(.chat)
        monitors.dismiss(.outsideClick)
        XCTAssertFalse(state.isExpanded, "leaving the teleprompter unpins the notch")
    }

    func testTurningTheTeleprompterOffFallsBackToChat() {
        interactor.click()
        interactor.selectMode(.teleprompter)
        var preferences = Preferences()
        preferences.features.teleprompter = false
        interactor.apply(preferences)
        XCTAssertEqual(state.mode, .chat)
    }
}
