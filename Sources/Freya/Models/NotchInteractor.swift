import Foundation

/// Use case: runs the pure state machine and carries out its commands through ports.
///
/// It is the only place that knows both the machine and the outside world, and it depends
/// only on protocols, so it can be tested with fakes.
@MainActor
final class NotchInteractor {
    let state: NotchState

    private var machine: NotchStateMachine
    private let panel: PanelPort
    private let monitors: DismissalMonitorPort
    private let scheduler: SchedulerPort
    private var cancelTimer: [NotchTimer: () -> Void] = [:]

    init(state: NotchState, panel: PanelPort, monitors: DismissalMonitorPort, scheduler: SchedulerPort) {
        self.state = state
        self.panel = panel
        self.monitors = monitors
        self.scheduler = scheduler
        machine = NotchStateMachine(behavior: state.behavior)
    }

    // MARK: - Inputs

    func hoverChanged(_ hovering: Bool) { send(.hoverChanged(hovering)) }
    func click() { send(.clicked) }
    func expand() { send(.expandRequested(pointerInside: panel.isPointerInside)) }
    func collapse() { send(.collapseRequested) }
    func setInteraction(_ interaction: Interaction) { send(.interactionChanged(interaction)) }

    func selectMode(_ mode: NotchMode) {
        state.mode = mode
        send(.interactionChanged(.none)) // the new module reports its own needs when it appears
    }

    /// Applies changed settings live: behavior flags and timings, and the expanded panel size.
    func apply(_ preferences: Preferences) {
        state.expandedSize = preferences.personalization.panelSize.size
        state.behavior = preferences.behavior
        if !preferences.features.teleprompter && state.mode == .teleprompter { state.mode = .chat }
        for command in machine.update(behavior: state.behavior) { run(command) }
        if state.isExpanded { panel.setFrame(state.targetFrame) }
    }

    func screenChanged(_ metrics: ScreenMetrics) {
        state.geometry = NotchGeometry(metrics: metrics)
        send(.screenChanged)
    }

    // MARK: - Machine <-> world

    private func send(_ event: NotchEvent) {
        for command in machine.handle(event) { run(command) }
    }

    private func run(_ command: NotchCommand) {
        switch command {
        case .setExpanded(true):
            // Grow the transparent panel first, instantly; only the views animate the shape.
            state.isExpanded = true
            panel.setFrame(state.targetFrame)
            panel.makeKey()
            monitors.start { [weak self] reason in self?.send(.dismissRequested(reason)) }
        case .setExpanded(false):
            state.isExpanded = false
            monitors.stop()
            panel.resignKey()
        case .resizePanel:
            panel.setFrame(state.targetFrame)
        case .schedule(let timer, let delay):
            cancelTimer[timer]?()
            cancelTimer[timer] = scheduler.schedule(after: delay) { [weak self] in
                self?.cancelTimer[timer] = nil
                self?.send(.timerFired(timer))
            }
        case .cancel(let timer):
            cancelTimer[timer]?()
            cancelTimer[timer] = nil
        }
    }
}
