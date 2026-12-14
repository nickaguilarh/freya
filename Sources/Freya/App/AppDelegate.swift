import AppKit
import SwiftUI

/// Composition root: the only place that creates concrete types and wires them together.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NotchWindowController?
    private let pushKeys = ModifierKeyMonitor()
    private var pushToTalk: PushToTalk?
    private var interactor: NotchInteractor?
    private var settingsWindow: SettingsWindowController?
    private var mainWindow: MainWindowController?
    private var settings: AppSettings?
    /// The database behind the work store, the board and the chat history. Created lazily, and again if the
    /// Turso URL or token change. See `stores(settings:debug:)`.
    private var stores: Stores?
    private var storesConfig: String?
    /// External MCP server (opt-in). Started and stopped by `reconcileMCP`.
    private var mcpServer: MCPHTTPServer?
    private var mcpPort: Int?
    private let externalAccess = ExternalAccessStatus()

    /// One database, three ports. Debug runs get one in-memory fake per port.
    struct Stores {
        let work: any WorkStore
        let board: any BoardStore
        let history: any ChatHistoryStore
        let search: any ChatSearchStore
        let checklist: any ChecklistStore
        let activity: any CardActivityStore
        let automation: any AutomationStore
        let project: any ProjectStore
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // No Dock icon. Redundant with `LSUIElement` in Info.plist, but also covers
        // launching the binary directly (e.g. from the command line).
        NSApp.setActivationPolicy(.accessory)

        let debug = DebugOptions(arguments: CommandLine.arguments)

        // Storage: real adapters, or in-memory ones for debug runs.
        let settings = AppSettings(
            store: debug.isActive ? InMemoryPreferencesStore(debug.preferences) : UserDefaultsPreferencesStore(),
            secrets: debug.isActive ? InMemorySecretStore() : KeychainSecretStore(),
            tursoSecrets: debug.isActive ? InMemorySecretStore() : KeychainSecretStore(service: "com.freya.app.turso", account: "auth-token"),
            mcpSecrets: debug.isActive ? InMemorySecretStore() : KeychainSecretStore(service: "com.freya.app.mcp", account: "bearer-token")
        )

        // Core.
        let metrics = ScreenMetricsProvider.current() ?? .placeholder
        let state = NotchState(geometry: NotchGeometry(metrics: metrics))
        // AI tools: one registry feeds both the in-app assistant and the external MCP server.
        // New capabilities are a new `AIToolProvider` registered below.
        let tools = AIToolRegistry(isEnabled: { [weak settings] id in
            settings?.preferences.aiTools.disabledProviders.contains(id) != true
        })
        let client = OpenAICompatibleClient(settings: settings, tools: tools)
        let chat = ChatSession(assistant: client)
        // Board and chat history are always stored locally. The work store flag and the Turso settings
        // only decide whether that same database is an embedded replica (read when it is created).
        let db = stores(settings: settings, debug: debug)
        let board = BoardSession(store: db.board, checklist: db.checklist, activity: db.activity, rewriter: CardRewriter(completion: client))
        tools.register(BoardToolbox(board: board))
        externalAccess.groups = tools.groups
        let history = ChatHistorySession(store: db.history, chat: chat)
        let teleprompter = TeleprompterSession(settings: settings)
        let (slack, slackShare) = makeSlack(settings: settings, debug: debug, tools: tools)
        let stack = AutomationComposition.make(settings: settings, debug: debug, db: db, board: board, chat: chat, slack: slack,
                                               client: client, tools: tools, currentChat: { [weak history] in history?.currentID })
        externalAccess.groups = tools.groups
        let (speaker, voiceModel) = makeVoice(settings: settings, debug: debug)
        let conversation = makeConversation(settings: settings, chat: chat, speaker: speaker, debug: debug)

        // Adapters.
        let window = NotchWindowController(state: state,
                                           settings: settings,
                                           chat: chat,
                                           modules: [ChatModule(session: chat, conversation: conversation), TeleprompterModule(session: teleprompter)])
        let interactor = NotchInteractor(state: state,
                                         panel: window,
                                         monitors: NSEventDismissalMonitor(),
                                         scheduler: TaskScheduler())
        let settingsWindow = makeSettingsWindow(settings: settings, client: client, debug: debug, stack: stack,
                                              speaker: speaker, voiceModel: voiceModel)

        let mainWindow = makeMainWindow(settings: settings, board: board, history: history, stack: stack, slackShare: slackShare,
                                        initialSection: debug.section ?? .tasks,
                                        settingsWindow: settingsWindow, interactor: interactor, chat: chat)
        Task { @MainActor in (await board.load(), await history.reload()) }
        stack.start()

        // Settings changes apply live.
        interactor.apply(settings.preferences)
        window.setHiddenFromCapture(settings.preferences.features.hideFromScreenSharing)
        // Settings → Teleprompter → "AI replies": a finished reply opens in the teleprompter.
        chat.onReplyFinished = { [weak settings, weak teleprompter, weak interactor, weak conversation] text in
            conversation?.replyArrived(text)
            // In a voice conversation the reply is spoken here; switching modes would end it.
            guard let settings, let teleprompter, conversation?.isActive != true,
                  settings.preferences.features.teleprompter,
                  settings.preferences.features.teleprompterReplies == .automatic else { return }
            teleprompter.load(script: text)
            interactor?.selectMode(.teleprompter)
            interactor?.expand() // show the reply even if the notch was closed
        }
        // Hold-to-talk works with the notch closed: it opens the notch on the chat first.
        let pushToTalk = PushToTalk(conversation: conversation) { [weak interactor] in
            interactor?.selectMode(.chat)
            interactor?.expand()
        }
        self.pushToTalk = pushToTalk
        pushKeys.onChange = { pushToTalk.keyChanged(isDown: $0) }
        func applyPushKey(_ features: FeatureFlags) { pushKeys.key = features.dictation ? features.pushToTalk : .off }
        applyPushKey(settings.preferences.features)
        NSApp.appearance = settings.preferences.personalization.appearance.nsAppearance
        settings.onChange = { [weak interactor, weak window, weak self, stack, tools, externalAccess, weak settings] in
            if let settings { stack.applySettings(settings.preferences, registry: tools, groups: externalAccess, debug: debug.isActive) }
            self?.reconcileMCP(tools: tools, debug: debug)
            interactor?.apply($0)
            if let self { self.pushKeys.key = $0.features.dictation ? $0.features.pushToTalk : .off }
            window?.setHiddenFromCapture($0.features.hideFromScreenSharing)
            NSApp.appearance = $0.personalization.appearance.nsAppearance
        }

        // Adapter input -> use case. Weak: the interactor already holds the window as a port.
        window.onHoverChange = { [weak interactor] in interactor?.hoverChanged($0) }
        window.onClick = { [weak interactor] in interactor?.click() }
        window.onScreenChange = { [weak interactor] in interactor?.screenChanged($0) }
        window.onInteractionChange = { [weak interactor] in interactor?.setInteraction($0) }
        window.onSelectMode = { [weak interactor] in interactor?.selectMode($0) }
        window.onOpenSettings = { [weak interactor, weak settingsWindow] in
            interactor?.collapse() // also removes the Escape/outside-click monitors
            settingsWindow?.show()
        }

        settings.onMCPTokenRotated = { [weak self] in self?.reconcileMCP(tools: tools, debug: debug) }
        settings.refreshMCPTokenState()

        window.show()
        (self.window, self.interactor) = (window, interactor)
        self.settingsWindow = settingsWindow
        self.mainWindow = mainWindow
        stack.notifications.onOpen = { [weak self] in self?.openNotificationRoute($0) }
        self.settings = settings
        reconcileMCP(tools: tools, debug: debug) // needs `self.settings`
        stack.applySettings(settings.preferences, registry: tools, groups: externalAccess, debug: debug.isActive)

        runDebugScript(debug, interactor: interactor, chat: chat, teleprompter: teleprompter)
        // The main window is the entry point. Debug runs only open it with --debug-main.
        if settings.preferences.features.mainWindow, !debug.isActive || debug.openMain {
            mainWindow.show()
        }
        // First launch: show the settings (in front of the main window) so the user can add an API key.
        let firstRun = settings.consumeFirstRun()
        if debug.openSettings || firstRun {
            settingsWindow.show()
            // Without an Edit menu, ⌘V into the API key field would not paste.
            NSLog("Main menu: %@", (NSApp.mainMenu?.items.map(\.title) ?? []).joined(separator: " | "))
        }
    }

    /// Opening Freya again (Finder, Spotlight, `open`) opens the main window, or the settings if that flag
    /// is off: an agent app has no Dock icon or menu bar to click, so this is the way in besides the gear.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        interactor?.collapse()
        if settings?.preferences.features.mainWindow == true {
            mainWindow?.show()
        } else {
            settingsWindow?.show()
        }
        return false
    }

    /// Who speaks replies, and the state of the local voice model. Debug runs never download Kokoro: the
    /// Kokoro slot is the Apple voice and the model reports an in-memory state.
    private func makeVoice(settings: AppSettings, debug: DebugOptions) -> (SpeechSynthesizing, VoiceModelStatus) {
        let tuning: () -> VoiceTuning = { [weak settings] in settings?.preferences.features.voiceTuning ?? VoiceTuning() }
        let apple = AppleSpeechSynthesizer(tuning: tuning)
        let kokoro: SpeechSynthesizing
        let model: VoiceModelStatus
        if debug.isActive {
            kokoro = apple
            model = InMemoryVoiceModel()
        } else {
            let real = KokoroSynthesizer(fallback: AppleSpeechSynthesizer(tuning: tuning),
                                         voice: { [weak settings] in settings?.preferences.features.kokoroVoice ?? "" },
                                         tuning: tuning)
            kokoro = real
            model = real
        }
        let router = RoutingSynthesizer(
            apple: apple,
            openAI: OpenAISynthesizer(settings: settings),
            kokoro: kokoro,
            engine: { [weak settings] in settings?.preferences.features.speechVoice ?? .kokoro })
        return (router, model)
    }

    private func makeConversation(settings: AppSettings, chat: ChatSession, speaker: SpeechSynthesizing,
                                  debug: DebugOptions) -> ConversationSession {
        ConversationSession(
            dictation: DictationSession(recognizer: RoutingRecognizer(
                apple: AppleSpeechRecognizer(),
                openAI: OpenAIRecognizer(settings: settings),
                engine: { [weak settings] in settings?.preferences.features.voiceEngine ?? .openAI },
                openAIAvailable: { [weak settings] in settings?.hasToken == true || settings?.preferences.ai.provider == .compatible }),
                pause: { [weak settings] in settings?.preferences.features.dictationPause ?? FeatureFlags.defaultDictationPause }),
            chat: chat,
            speaker: speaker,
            speaksReplies: { [weak settings] in settings?.preferences.features.speakReplies ?? false },
            language: { [weak settings] in settings?.preferences.features.dictationLanguage.nilIfEmpty },
            activity: debug.isActive ? InMemoryVoiceActivity() : MicVoiceActivityDetector(),
            bargeIn: { [weak settings] in settings?.preferences.features.voiceBargeIn ?? false })
    }

    /// Starts, restarts or stops the external MCP server so it matches the settings. Never runs in debug
    /// runs, and never without a token.
    private func reconcileMCP(tools: AIToolRegistry, debug: DebugOptions) {
        guard let settings else { return }
        let config = settings.preferences.aiTools
        let wanted = config.externalEnabled && !debug.isActive && settings.mcpToken()?.isEmpty == false
        if !wanted {
            mcpServer?.stop()
            mcpServer = nil
            mcpPort = nil
            externalAccess.state = .stopped
            return
        }
        if mcpServer != nil, mcpPort == config.port { return }
        mcpServer?.stop()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let server = MCPHTTPServer(handler: MCPHandler(tools: tools, version: version),
                                   token: { [weak settings] in settings?.mcpToken() })
        server.onStateChange = { [weak self] state in
            switch state {
            case .stopped: self?.externalAccess.state = .stopped
            case .running(let port): self?.externalAccess.state = .running(port: port)
            case .failed(let message): self?.externalAccess.state = .failed(message)
            }
        }
        do {
            try server.start(port: config.port)
            mcpServer = server
            mcpPort = config.port
        } catch {
            externalAccess.state = .failed(error.localizedDescription)
            mcpServer = nil
            mcpPort = nil
        }
    }

    /// Slack goes through the tools of the Slack MCP server (one sign-in for reading and sending).
    private func makeSlack(settings: AppSettings, debug: DebugOptions, tools: AIToolRegistry) -> (any SlackPort, SlackShareSession) {
        let mcp = SlackMCPClient(tools: tools)
        let slack: any SlackPort = debug.isActive ? InMemorySlack() : mcp
        let share = SlackShareSession(slack: slack,
                                      channel: { [weak settings] in settings?.preferences.slackChannel?.nilIfEmpty },
                                      isEnabled: { debug.isActive || mcp.isAvailable })
        return (slack, share)
    }

    private func makeSettingsWindow(settings: AppSettings, client: OpenAICompatibleClient, debug: DebugOptions,
                                    stack: AutomationStack, speaker: SpeechSynthesizing,
                                    voiceModel: VoiceModelStatus) -> SettingsWindowController {
        SettingsWindowController { onPaneChange in
            AnyView(SettingsView(settings: settings,
                                 catalog: client,
                                 initialPane: SettingsPane(argument: debug.pane),
                                 checkStorage: { [weak self, weak settings] in
                                     guard let self, let settings, let store = self.workStore(settings: settings, debug: debug) else {
                                         throw StorageSetupError.disabled
                                     }
                                     try await store.checkConnection()
                                 },
                                 onPaneChange: onPaneChange,
                                 sendTestReminder: { [notifications = stack.notifications] in
                                     Task { @MainActor in
                                         guard await notifications.requestAuthorization() else { return }
                                         await notifications.post(title: "Freya", body: "This is a test reminder.", identifier: "freya.test")
                                     }
                                 },
                                 voiceModel: voiceModel,
                                 testVoice: { text, language in speaker.speak(text, language: language, onFinished: {}) }))
        }
    }

    private let navigation = MainNavigation()

    /// A clicked notification goes where it came from: the notch chat, or a section of the main window.
    private func openNotificationRoute(_ route: NotificationRoute) {
        switch route {
        case .none:
            break
        case .chat:
            interactor?.selectMode(.chat)
            interactor?.expand()
        case .tasks, .automations:
            navigation.requested = route == .tasks ? .tasks : .automations
            mainWindow?.show()
        }
    }

    // swiftlint:disable:next function_parameter_count
    private func makeMainWindow(settings: AppSettings, board: BoardSession, history: ChatHistorySession, stack: AutomationStack,
                                slackShare: SlackShareSession, initialSection: MainSection,
                                settingsWindow: SettingsWindowController, interactor: NotchInteractor,
                                chat: ChatSession) -> MainWindowController {
        let access = externalAccess
        let navigation = navigation
        return MainWindowController { [settings, weak settingsWindow, weak interactor, weak chat] in
            AnyView(MainView(features: settings.preferences.features,
                             board: board,
                             history: history,
                             automations: stack.automations,
                             projects: stack.projects,
                             settings: settings,
                             externalAccess: access,
                             mcpClient: stack.mcpClient,
                             transfer: stack.transfer,
                             calendarStatus: { stack.calendar.authorizationStatus() },
                             requestCalendarAccess: { await stack.calendar.requestAccess() },
                             initialSection: initialSection,
                             navigation: navigation,
                             slackShare: slackShare,
                             onOpenSettings: { settingsWindow?.show() },
                             onOpenInNotch: {
                                 interactor?.selectMode(.chat)
                                 interactor?.expand()
                             },
                             onContinueRun: { trace in
                                 let outcome = trace.finalText ?? trace.error ?? ""
                                 chat?.appendAssistantMessage("Ask me about the run of \"\(trace.title)\".\n\n\(outcome)",
                                                              context: trace.chatContext())
                                 interactor?.selectMode(.chat)
                                 interactor?.expand()
                             }))
        }
    }

    /// The database, built on first use. It is an embedded replica only when `FeatureFlags.workStore` is on and a
    /// Turso URL and token are set; otherwise it is the local file. Debug runs get in-memory fakes. It is rebuilt
    /// when that configuration changes, but the board and history sessions keep the one they were built with
    /// until the next launch. Callers must not keep the returned stores across settings changes.
    private func stores(settings: AppSettings, debug: DebugOptions) -> Stores {
        let sync = settings.preferences.features.workStore
        let url = sync ? settings.preferences.tursoURL : nil
        let token = sync ? settings.tursoToken() : nil
        let config = "\(url ?? "")\n\(token ?? "")"
        if let stores, storesConfig == config { return stores }

        let built: Stores
        if debug.isActive {
            let memory = InMemoryChatHistoryStore()
            built = Stores(work: InMemoryWorkStore(), board: InMemoryBoardStore(), history: memory, search: memory,
                           checklist: InMemoryChecklistStore(), activity: InMemoryCardActivityStore(),
                           automation: InMemoryAutomationStore(), project: InMemoryProjectStore())
        } else {
            let remote = url.flatMap { url in token.flatMap { $0.isEmpty ? nil : (url: url, authToken: $0) } }
            let libsql = LibsqlWorkStore(remote: remote)
            built = Stores(work: libsql, board: libsql, history: libsql, search: libsql, checklist: libsql, activity: libsql,
                           automation: libsql, project: libsql)
        }
        stores = built
        storesConfig = config
        return built
    }

    /// The work store, only when its flag is on (it backs "Test connection" in the settings).
    private func workStore(settings: AppSettings, debug: DebugOptions) -> (any WorkStore)? {
        guard settings.preferences.features.workStore else { return nil }
        return stores(settings: settings, debug: debug).work
    }

    /// Dev aid, see `DebugOptions`. Lets us capture the notch without moving the mouse.
    private func runDebugScript(_ debug: DebugOptions, interactor: NotchInteractor, chat: ChatSession, teleprompter: TeleprompterSession) {
        guard debug.expand else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            interactor.expand()
            interactor.selectMode(debug.mode)
            if debug.prompt { teleprompter.start() }
            if let message = debug.message { Task { await chat.send(message) } }
            guard !debug.hold, !debug.keepOpen else { return }
            try? await Task.sleep(for: .seconds(3))
            interactor.collapse()
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

private enum StorageSetupError: LocalizedError {
    case disabled
    var errorDescription: String? { "Turn on the work database first." }
}
