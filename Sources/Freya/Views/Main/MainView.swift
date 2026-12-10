import SwiftUI

/// The main window: an icon rail, a contextual panel (Tasks only) and the selected section.
struct MainView: View {
    let features: FeatureFlags
    let board: BoardSession
    let history: ChatHistorySession
    let automations: AutomationSession
    let projects: ProjectSession
    let settings: AppSettings
    let externalAccess: ExternalAccessStatus
    let mcpClient: MCPClientSession
    let transfer: BoardTransferSession
    let calendarStatus: () -> CalendarAccess
    let requestCalendarAccess: () async -> Bool
    /// The section shown first (debug runs can pick one).
    var initialSection: MainSection = .tasks
    let navigation: MainNavigation
    let slackShare: SlackShareSession
    let onOpenSettings: () -> Void
    let onOpenInNotch: () -> Void
    /// Opens the notch chat with an automation run as context.
    let onContinueRun: (AutomationRunTrace) -> Void

    @State private var selection: MainSection = .tasks
    @State private var toast: Toast?

    /// ⌘1…⌘5 jump to a section and ⌘, opens the settings.
    private var navigationShortcuts: some View {
        let sections = MainSection.enabled(in: features)
        return ZStack {
            ForEach(Array(sections.prefix(9).enumerated()), id: \.element) { index, section in
                Button("") { selection = section }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
            }
            Button("", action: onOpenSettings).keyboardShortcut(",", modifiers: .command)
        }
        .opacity(0).frame(width: 0, height: 0).allowsHitTesting(false).accessibilityHidden(true)
    }

    private func consumeNavigation() {
        guard let section = navigation.requested else { return }
        navigation.requested = nil
        if MainSection.enabled(in: features).contains(section) { selection = section }
    }

    var body: some View {
        HStack(spacing: 0) {
            MainRail(sections: MainSection.enabled(in: features),
                     selection: $selection,
                     onOpenSettings: onOpenSettings)
            if selection.hasPanel {
                TasksPanel(board: board, transfer: transfer)
            }
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.window)
        .overlay(alignment: .bottom) {
            if let toast {
                ToastView(toast: toast)
                    .padding(.bottom, 18)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: toast)
        .background { navigationShortcuts }
        .onAppear {
            selection = initialSection
            consumeNavigation()
        }
        .onChange(of: navigation.requested) { _, _ in consumeNavigation() }
        .onChange(of: slackShare.status) { _, status in show(status) }
        .onChange(of: transfer.status) { _, status in show(status) }
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .tasks:
            BoardView(session: board, onShareCard: share)
        case .history:
            ChatHistoryView(history: history, onOpenInNotch: onOpenInNotch)
        case .automations:
            AutomationsView(session: automations, projects: projects, board: board, onContinueInChat: onContinueRun)
        case .projects:
            ProjectsView(session: projects, board: board)
        case .integrations:
            IntegrationsView(settings: settings,
                             externalAccess: externalAccess,
                             mcpClient: mcpClient,
                             calendarStatus: calendarStatus,
                             requestCalendarAccess: requestCalendarAccess,
                             share: slackShare,
                             onShareBoardSummary: shareSummary)
        }
    }

    private func share(_ card: BoardCard) {
        guard let column = board.columns.first(where: { $0.id == card.columnID }),
              let owner = board.boards.first(where: { $0.id == column.boardID }) else { return }
        Task { await slackShare.shareCard(card, board: owner, column: column) }
    }

    private func shareSummary() async {
        guard let selected = board.selectedBoard else { return }
        await slackShare.shareBoardSummary(board: selected, columns: board.columns, cards: board.columns.flatMap { board.cards(in: $0.id) })
    }

    private func show(_ status: BoardTransferStatus) {
        switch status {
        case .done(let text): show(Toast(text: text, isError: false))
        case .failed(let text): show(Toast(text: text, isError: true))
        case .idle, .working: return
        }
        transfer.dismissStatus()
    }

    /// One sleep per toast, no polling. A newer toast replaces the older one; the stale sleep
    /// only dismisses its own toast.
    private func show(_ status: SlackShareSession.Status) {
        let next: Toast
        switch status {
        case .sent(let text): next = Toast(text: text, isError: false)
        case .failed(let text): next = Toast(text: text, isError: true)
        case .idle, .sending: return
        }
        show(next)
    }

    private func show(_ next: Toast) {
        toast = next
        Task {
            try? await Task.sleep(for: .seconds(4))
            if toast?.id == next.id { toast = nil }
        }
    }
}

private struct Toast: Equatable {
    let id = UUID()
    let text: String
    let isError: Bool
}

private struct ToastView: View {
    let toast: Toast

    var body: some View {
        Label(toast.text, systemImage: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(toast.isError ? Color.red.opacity(0.85) : Color.black.opacity(0.8), in: Capsule())
            .shadow(color: .black.opacity(0.3), radius: 8, y: 3)
            .accessibilityElement(children: .combine)
    }
}
