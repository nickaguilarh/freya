import XCTest

final class NotchStateMachineTests: XCTestCase {
    private let behavior = NotchBehavior.standard
    private var machine = NotchStateMachine()

    override func setUp() {
        machine = NotchStateMachine(behavior: behavior)
    }

    // MARK: Expanding

    func testHoverStartsDebounceInsteadOfExpanding() {
        let commands = machine.handle(.hoverChanged(true))
        XCTAssertTrue(commands.contains(.schedule(.hoverDebounce, after: behavior.hoverDebounce)))
        XCTAssertFalse(machine.isExpanded)
    }

    func testLeavingBeforeDebounceCancelsIt() {
        _ = machine.handle(.hoverChanged(true))
        XCTAssertEqual(machine.handle(.hoverChanged(false)), [.cancel(.hoverDebounce)])
        XCTAssertTrue(machine.handle(.timerFired(.hoverDebounce)).isEmpty)
        XCTAssertFalse(machine.isExpanded)
    }

    func testDebounceFiringWhileHoveringExpands() {
        _ = machine.handle(.hoverChanged(true))
        let commands = machine.handle(.timerFired(.hoverDebounce))
        XCTAssertTrue(commands.contains(.setExpanded(true)))
        XCTAssertTrue(machine.isExpanded)
    }

    func testClickExpandsImmediately() {
        XCTAssertTrue(machine.handle(.clicked).contains(.setExpanded(true)))
    }

    func testExpandingWithPointerOutsideStartsAutoCollapse() {
        let commands = machine.handle(.expandRequested(pointerInside: false))
        XCTAssertTrue(commands.contains(.schedule(.autoCollapse, after: behavior.autoCollapseDelay)))
    }

    func testExpandingWithPointerInsideDoesNotStartAutoCollapse() {
        let commands = machine.handle(.expandRequested(pointerInside: true))
        XCTAssertFalse(commands.contains(.schedule(.autoCollapse, after: behavior.autoCollapseDelay)))
    }

    func testExpandingTwiceIsANoOp() {
        _ = machine.handle(.clicked)
        XCTAssertFalse(machine.handle(.clicked).contains(.setExpanded(true)))
    }

    // MARK: Auto-collapse

    func testPointerLeavingExpandedPanelSchedulesAutoCollapse() {
        _ = machine.handle(.clicked)
        let commands = machine.handle(.hoverChanged(false))
        XCTAssertTrue(commands.contains(.schedule(.autoCollapse, after: behavior.autoCollapseDelay)))
    }

    func testPointerReturningCancelsAutoCollapse() {
        _ = machine.handle(.clicked)
        _ = machine.handle(.hoverChanged(false))
        XCTAssertTrue(machine.handle(.hoverChanged(true)).contains(.cancel(.autoCollapse)))
    }

    func testAutoCollapseTimerCollapses() {
        _ = machine.handle(.clicked)
        XCTAssertTrue(machine.handle(.timerFired(.autoCollapse)).contains(.setExpanded(false)))
        XCTAssertFalse(machine.isExpanded)
    }

    // MARK: Collapsing

    func testCollapseSchedulesPanelShrinkAfterTheAnimation() {
        _ = machine.handle(.clicked)
        let commands = machine.handle(.collapseRequested)
        XCTAssertTrue(commands.contains(.setExpanded(false)))
        XCTAssertTrue(commands.contains(.schedule(.panelShrink, after: behavior.panelShrinkDelay)))
        XCTAssertTrue(machine.isShrinkPending)
    }

    func testPanelShrinkResizesAndClearsPending() {
        _ = machine.handle(.clicked)
        _ = machine.handle(.collapseRequested)
        XCTAssertEqual(machine.handle(.timerFired(.panelShrink)), [.resizePanel])
        XCTAssertFalse(machine.isShrinkPending)
    }

    func testCollapsingWhenCollapsedIsANoOp() {
        XCTAssertFalse(machine.handle(.collapseRequested).contains(.setExpanded(false)))
        XCTAssertFalse(machine.isShrinkPending)
    }

    func testHoverIsIgnoredWhileThePanelIsShrinking() {
        _ = machine.handle(.clicked)
        _ = machine.handle(.collapseRequested)
        let commands = machine.handle(.hoverChanged(true))
        XCTAssertFalse(commands.contains(.schedule(.hoverDebounce, after: behavior.hoverDebounce)))
    }

    func testReExpandingCancelsAPendingShrink() {
        _ = machine.handle(.clicked)
        _ = machine.handle(.collapseRequested)
        let commands = machine.handle(.clicked)
        XCTAssertTrue(commands.contains(.cancel(.panelShrink)))
        XCTAssertFalse(machine.isShrinkPending)
    }

    // MARK: Screens

    func testScreenChangeResizesPanel() {
        XCTAssertEqual(machine.handle(.screenChanged), [.resizePanel])
    }

    func testScreenChangeDuringShrinkIsLeftToTheShrink() {
        _ = machine.handle(.clicked)
        _ = machine.handle(.collapseRequested)
        XCTAssertTrue(machine.handle(.screenChanged).isEmpty)
    }
}

// MARK: - Keeping the notch open while a module is in use

extension NotchStateMachineTests {
    func testAutoCollapseIsIgnoredWhileInteracting() {
        var machine = NotchStateMachine()
        _ = machine.handle(.clicked)
        _ = machine.handle(.interactionChanged(.active))
        XCTAssertTrue(machine.handle(.timerFired(.autoCollapse)).isEmpty)
        XCTAssertTrue(machine.isExpanded)
    }

    func testPointerLeavingWhileInteractingDoesNotScheduleAutoCollapse() {
        var machine = NotchStateMachine()
        _ = machine.handle(.clicked)
        _ = machine.handle(.interactionChanged(.active))
        let commands = machine.handle(.hoverChanged(false))
        XCTAssertEqual(commands, [.cancel(.hoverDebounce), .cancel(.autoCollapse)])
    }

    func testInteractionStartingCancelsAPendingAutoCollapse() {
        var machine = NotchStateMachine()
        _ = machine.handle(.clicked)
        _ = machine.handle(.hoverChanged(false))
        XCTAssertEqual(machine.handle(.interactionChanged(.active)), [.cancel(.autoCollapse)])
    }

    func testInteractionEndingWithPointerAwayStartsTheCountdown() {
        var machine = NotchStateMachine()
        _ = machine.handle(.expandRequested(pointerInside: false))
        _ = machine.handle(.interactionChanged(.active))
        let commands = machine.handle(.interactionChanged(.none))
        XCTAssertEqual(commands, [.schedule(.autoCollapse, after: NotchBehavior.standard.autoCollapseDelay)])
    }

    func testInteractionEndingWithPointerOverThePanelKeepsItOpen() {
        var machine = NotchStateMachine()
        _ = machine.handle(.hoverChanged(true))
        _ = machine.handle(.timerFired(.hoverDebounce))
        _ = machine.handle(.interactionChanged(.active))
        XCTAssertTrue(machine.handle(.interactionChanged(.none)).isEmpty)
    }

    func testExplicitCollapseStillWorksWhileInteracting() {
        var machine = NotchStateMachine()
        _ = machine.handle(.clicked)
        _ = machine.handle(.interactionChanged(.active))
        XCTAssertTrue(machine.handle(.collapseRequested).contains(.setExpanded(false)))
        XCTAssertFalse(machine.isInteracting)
    }

    func testInteractionIsIgnoredWhileCollapsed() {
        var machine = NotchStateMachine()
        XCTAssertTrue(machine.handle(.interactionChanged(.active)).isEmpty)
        XCTAssertFalse(machine.isInteracting)
    }
}

// MARK: - Feature flags

extension NotchStateMachineTests {
    func testHoverDoesNotScheduleExpansionWhenFlagIsOff() {
        var machine = NotchStateMachine(behavior: NotchBehavior.with { $0.hoverToExpand = false })
        XCTAssertFalse(machine.handle(.hoverChanged(true)).contains(.schedule(.hoverDebounce, after: NotchBehavior.standard.hoverDebounce)))
        XCTAssertTrue(machine.handle(.clicked).contains(.setExpanded(true)))
    }

    func testPointerLeavingDoesNotCollapseWhenAutoCollapseIsOff() {
        var machine = NotchStateMachine(behavior: NotchBehavior.with { $0.autoCollapse = false })
        _ = machine.handle(.clicked)
        XCTAssertEqual(machine.handle(.hoverChanged(false)), [.cancel(.hoverDebounce), .cancel(.autoCollapse)])
    }

    func testUpdatingBehaviorCancelsTimersTheNewFlagsDisable() {
        var machine = NotchStateMachine()
        let commands = machine.update(behavior: NotchBehavior.with { $0.hoverToExpand = false; $0.autoCollapse = false })
        XCTAssertEqual(commands, [.cancel(.autoCollapse), .cancel(.hoverDebounce)])
    }

    func testCustomDelaysAreUsed() {
        var machine = NotchStateMachine(behavior: NotchBehavior.with { $0.hoverDebounce = .milliseconds(400); $0.autoCollapseDelay = .seconds(3) })
        XCTAssertTrue(machine.handle(.hoverChanged(true)).contains(.schedule(.hoverDebounce, after: .milliseconds(400))))
    }
}

private extension NotchBehavior {
    static func with(_ change: (inout NotchBehavior) -> Void) -> NotchBehavior {
        var behavior = NotchBehavior.standard
        change(&behavior)
        return behavior
    }
}

// MARK: - Pinned (teleprompter)

extension NotchStateMachineTests {
    func testOutsideClickIsIgnoredWhilePinned() {
        var machine = NotchStateMachine()
        _ = machine.handle(.clicked)
        _ = machine.handle(.interactionChanged(.pinned))
        XCTAssertTrue(machine.handle(.dismissRequested(.outsideClick)).isEmpty)
        XCTAssertTrue(machine.isExpanded)
    }

    func testEscapeStillClosesAPinnedNotch() {
        var machine = NotchStateMachine()
        _ = machine.handle(.clicked)
        _ = machine.handle(.interactionChanged(.pinned))
        XCTAssertTrue(machine.handle(.dismissRequested(.escape)).contains(.setExpanded(false)))
        XCTAssertEqual(machine.interaction, .none)
    }

    func testOutsideClickClosesAnUnpinnedNotch() {
        var machine = NotchStateMachine()
        _ = machine.handle(.clicked)
        _ = machine.handle(.interactionChanged(.active))
        XCTAssertTrue(machine.handle(.dismissRequested(.outsideClick)).contains(.setExpanded(false)))
    }

    func testPinningStopsTheAutoCollapse() {
        var machine = NotchStateMachine()
        _ = machine.handle(.clicked)
        XCTAssertEqual(machine.handle(.interactionChanged(.pinned)), [.cancel(.autoCollapse)])
        XCTAssertTrue(machine.handle(.timerFired(.autoCollapse)).isEmpty)
    }

    func testUnpinningWithThePointerAwayStartsTheCountdown() {
        var machine = NotchStateMachine()
        _ = machine.handle(.expandRequested(pointerInside: false))
        _ = machine.handle(.interactionChanged(.pinned))
        XCTAssertEqual(machine.handle(.interactionChanged(.none)),
                       [.schedule(.autoCollapse, after: NotchBehavior.standard.autoCollapseDelay)])
    }
}
