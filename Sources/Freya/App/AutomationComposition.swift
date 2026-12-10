import AppKit

/// Everything the automation, reminder, MCP-client, calendar and transfer features need, built in one place so
/// `AppDelegate` stays small. Part of the composition root: the only code that creates these concrete adapters.
@MainActor
struct AutomationStack {
    let automations: AutomationSession
    let projects: ProjectSession
    let reminders: DueReminderSession
    let mcpClient: MCPClientSession
    let transfer: BoardTransferSession
    let notifications: any NotificationPort
    let calendar: any CalendarPort

    /// Connects or disconnects the external MCP servers so they match the settings (idempotent).
    func applySettings(_ preferences: Preferences, registry: AIToolRegistry, groups: ExternalAccessStatus, debug: Bool) {
        reminders.refresh()
        Task { @MainActor in
            await mcpClient.apply(servers: preferences.mcpServers, enabled: preferences.features.mcpClient && !debug)
            groups.groups = registry.groups
        }
    }

    /// Loads the stored data, arms the timers and listens for the Mac waking up.
    func start() {
        Task { @MainActor in
            await projects.load()
            await automations.load()
            reminders.refresh()
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                automations.systemDidWake()
                reminders.refresh()
            }
        }
    }
}

enum AutomationComposition {
    @MainActor
    // swiftlint:disable:next function_parameter_count
    static func make(settings: AppSettings, debug: DebugOptions, db: AppDelegate.Stores, board: BoardSession, chat: ChatSession,
                     slack: any SlackPort, client: OpenAICompatibleClient, tools: AIToolRegistry,
                     currentChat: @escaping () -> UUID? = { nil }) -> AutomationStack {
        let notifications: any NotificationPort = debug.isActive ? InMemoryNotifications() : UserNotificationCenterAdapter()
        let calendar: any CalendarPort = debug.isActive ? InMemoryCalendar() : EventKitCalendar()
        let scheduler = TaskScheduler()

        let projects = ProjectSession(store: db.project)
        let runner = AssistantAutomationRunner(client: client, registry: tools, projects: projects)
        let delivery = AutomationDeliveryPorts(
            postSlack: { [weak settings] text, channel in
                guard let target = channel ?? settings?.preferences.slackChannel, !target.isEmpty else { throw AutomationDeliveryError.noChannel }
                try await slack.postMessage(text, channel: target)
            },
            addCard: { [weak board] columnID, title, notes in
                guard let board else { return }
                await board.addCard(title: title, to: columnID)
                guard var card = board.cards(in: columnID).last, card.title == title.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
                card.notes = notes
                await board.updateCard(card)
            },
            appendChat: { [weak chat] text, context in chat?.appendAssistantMessage(text, context: context) },
            keepChatContext: { [weak settings] in settings?.preferences.features.automationChatContext ?? true },
            defaultSlackChannel: { [weak settings] in settings?.preferences.slackChannel })
        let automations = AutomationSession(store: db.automation, runner: runner, tools: tools, notifications: notifications,
                                            scheduler: scheduler, delivery: delivery)

        // Tool groups: each is a provider; the chat and the MCP server see them through the one registry.
        tools.register(AutomationToolbox(session: automations))
        tools.register(ShortcutProvider(session: automations))
        tools.register(ProjectToolbox(session: projects))
        tools.register(ChatHistoryToolbox(history: db.history, search: db.search,
                                          isEnabled: { [weak settings] in settings?.preferences.features.chatMemory ?? true },
                                          currentChat: currentChat))
        tools.register(GitToolbox(history: debug.isActive ? InMemoryGitHistory() : GitCLIHistory(), projects: projects))
        tools.register(CalendarToolbox(calendar: calendar, isEnabled: { [weak settings] in settings?.preferences.features.calendar == true }))

        let reminders = DueReminderSession(board: board, notifications: notifications, scheduler: TaskScheduler(),
                                           config: { [weak settings] in settings?.preferences.reminders ?? RemindersConfig() })
        board.onCardsChanged = { [weak reminders] in reminders?.refresh() }

        let mcpSecrets: any KeyedSecretStore = debug.isActive ? InMemoryKeyedSecretStore() : KeychainKeyedSecretStore()
        let mcpAuth: any MCPOAuthAuthorizing = debug.isActive ? InMemoryMCPAuth() : MCPOAuthManager(secrets: mcpSecrets)
        let mcpClient = MCPClientSession(
            registry: tools,
            secrets: mcpSecrets,
            auth: mcpAuth,
            makeTransport: { config, secrets in
                switch config.transport {
                case .stdio(let command, let args):
                    MCPStdioTransport(command: command, args: args, environment: secrets)
                case .http(let url):
                    MCPHTTPClientTransport(url: url, headers: secrets, tokenProvider: { [serverID = config.id] forceRefresh in
                        try await mcpAuth.accessToken(serverID: serverID, forceRefresh: forceRefresh)
                    })
                }
            })

        let transfer = BoardTransferSession(board: board, dialogs: debug.isActive ? InMemoryFileDialogs() : FileDialogs())
        return AutomationStack(automations: automations, projects: projects, reminders: reminders, mcpClient: mcpClient,
                               transfer: transfer, notifications: notifications, calendar: calendar)
    }
}

private enum AutomationDeliveryError: LocalizedError {
    case noChannel

    var errorDescription: String? {
        switch self {
        case .noChannel: "No Slack channel is set (in the automation, the project or Integrations)."
        }
    }
}
