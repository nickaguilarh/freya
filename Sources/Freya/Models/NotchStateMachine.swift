import Foundation

/// Delayed work the machine can ask for. The outside world fires them back as events.
enum NotchTimer: Hashable {
    case hoverDebounce  // pointer rested on the collapsed notch long enough
    case autoCollapse   // pointer stayed off the expanded panel long enough
    case panelShrink    // collapse animation finished; the panel can shrink
}

/// Things that happen to the notch.
enum NotchEvent: Equatable {
    case hoverChanged(Bool)
    case clicked
    /// Expand from code. `pointerInside` says whether the pointer is over the panel right now.
    case expandRequested(pointerInside: Bool)
    /// Collapse from anywhere: outside click, Escape, collapse button, code.
    case collapseRequested
    case timerFired(NotchTimer)
    case screenChanged
    /// A module reports how much it needs the notch to stay open.
    case interactionChanged(Interaction)
    /// A click outside or Escape. A pinned notch (teleprompter) ignores outside clicks.
    case dismissRequested(DismissReason)
}

/// What the outside world must do in response.
enum NotchCommand: Equatable {
    case setExpanded(Bool)
    case resizePanel
    case schedule(NotchTimer, after: Duration)
    case cancel(NotchTimer)
}

/// Pure expand/collapse logic: events in, commands out. No AppKit, no clocks, no side effects.
///
/// Expand triggers:   hover (debounced) or a click on the collapsed notch.
/// Collapse triggers: click outside, Escape, the collapse button, or the pointer staying
///                    off the panel for `NotchBehavior.autoCollapseDelay`.
struct NotchStateMachine {
    private(set) var isExpanded = false
    private(set) var isHovering = false
    /// True between a collapse and the moment the panel is actually shrunk.
    private(set) var isShrinkPending = false
    /// How much the active module needs the notch to stay open.
    private(set) var interaction = Interaction.none
    /// True while a module is in use. Suppresses the auto-collapse.
    var isInteracting: Bool { interaction != .none }

    private(set) var behavior: NotchBehavior

    init(behavior: NotchBehavior = .standard) {
        self.behavior = behavior
    }

    /// Applies new settings at runtime and cancels timers they have just switched off.
    mutating func update(behavior newBehavior: NotchBehavior) -> [NotchCommand] {
        behavior = newBehavior
        var commands: [NotchCommand] = []
        if !newBehavior.autoCollapse { commands.append(.cancel(.autoCollapse)) }
        if !newBehavior.hoverToExpand { commands.append(.cancel(.hoverDebounce)) }
        return commands
    }

    mutating func handle(_ event: NotchEvent) -> [NotchCommand] {
        switch event {
        case .hoverChanged(let hovering):
            return hoverChanged(hovering)
        case .clicked:
            return expand(pointerInside: true)
        case .expandRequested(let pointerInside):
            return expand(pointerInside: pointerInside)
        case .collapseRequested:
            return collapse()
        case .timerFired(let timer):
            return timerFired(timer)
        case .screenChanged:
            // A pending shrink will apply the right frame when it fires.
            return isShrinkPending ? [] : [.resizePanel]
        case .interactionChanged(let interaction):
            return interactionChanged(interaction)
        case .dismissRequested(let reason):
            if reason == .outsideClick && interaction == .pinned { return [] }
            return collapse()
        }
    }

    // MARK: - Transitions

    private mutating func hoverChanged(_ hovering: Bool) -> [NotchCommand] {
        isHovering = hovering
        var commands: [NotchCommand] = [.cancel(.hoverDebounce)]

        if isExpanded {
            // Pointer left the panel: collapse after a delay. Coming back cancels it.
            let stayOpen = hovering || isInteracting || !behavior.autoCollapse
            commands.append(stayOpen ? .cancel(.autoCollapse)
                                     : .schedule(.autoCollapse, after: behavior.autoCollapseDelay))
            return commands
        }

        // Ignore hover while the panel is still shrinking after a collapse.
        if hovering && !isShrinkPending && behavior.hoverToExpand {
            commands.append(.schedule(.hoverDebounce, after: behavior.hoverDebounce))
        }
        return commands
    }

    private mutating func timerFired(_ timer: NotchTimer) -> [NotchCommand] {
        switch timer {
        case .hoverDebounce:
            // Expand only if the pointer is still over the notch.
            guard isHovering, !isExpanded else { return [] }
            return expand(pointerInside: true)
        case .autoCollapse:
            guard !isInteracting else { return [] }
            return collapse()
        case .panelShrink:
            isShrinkPending = false
            return [.resizePanel]
        }
    }

    private mutating func interactionChanged(_ newInteraction: Interaction) -> [NotchCommand] {
        guard isExpanded else { return [] }
        interaction = newInteraction
        if isInteracting { return [.cancel(.autoCollapse)] }
        // Interaction ended with the pointer already away: start the countdown now.
        return isHovering || !behavior.autoCollapse ? [] : [.schedule(.autoCollapse, after: behavior.autoCollapseDelay)]
    }

    private mutating func expand(pointerInside: Bool) -> [NotchCommand] {
        var commands: [NotchCommand] = [.cancel(.hoverDebounce), .cancel(.autoCollapse), .cancel(.panelShrink)]
        isShrinkPending = false
        guard !isExpanded else { return commands }

        isExpanded = true
        interaction = .none
        commands.append(.setExpanded(true))
        // Expanded with the pointer elsewhere (e.g. from code): no "exit" event will come,
        // so start the auto-collapse countdown right away.
        if !pointerInside && behavior.autoCollapse {
            commands.append(.schedule(.autoCollapse, after: behavior.autoCollapseDelay))
        }
        return commands
    }

    private mutating func collapse() -> [NotchCommand] {
        let commands: [NotchCommand] = [.cancel(.hoverDebounce), .cancel(.autoCollapse)]
        guard isExpanded else { return commands }

        isExpanded = false
        interaction = .none
        isShrinkPending = true
        // Shrink the panel only once the animation has finished, so the menu bar items next to
        // the notch become clickable again without cutting the animation short.
        return commands + [.setExpanded(false), .schedule(.panelShrink, after: behavior.panelShrinkDelay)]
    }
}
