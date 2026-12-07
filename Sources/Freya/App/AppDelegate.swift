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

    func applicationDidFinishLaunching(_ notification: Notification) {
        // No Dock icon. Redundant with `LSUIElement` in Info.plist, but also covers
        // launching the binary directly (e.g. from the command line).
        NSApp.setActivationPolicy(.accessory)

        let debug = DebugOptions(arguments: CommandLine.arguments)

        // Storage: real adapters, or in-memory ones for debug runs.
        let settings = AppSettings(
            store: debug.isActive ? InMemoryPreferencesStore(debug.preferences) : UserDefaultsPreferencesStore(),
            secrets: debug.isActive ? InMemorySecretStore() : KeychainSecretStore()
        )

        // Core.
        let metrics = ScreenMetricsProvider.current() ?? .placeholder
        let state = NotchState(geometry: NotchGeometry(metrics: metrics))
        let client = OpenAICompatibleClient(settings: settings)
        let chat = ChatSession(assistant: client)
        let teleprompter = TeleprompterSession(settings: settings)
        let conversation = ConversationSession(
            dictation: DictationSession(recognizer: RoutingRecognizer(
                apple: AppleSpeechRecognizer(),
                openAI: OpenAIRecognizer(settings: settings),
                engine: { [weak settings] in settings?.preferences.features.voiceEngine ?? .openAI },
                openAIAvailable: { [weak settings] in settings?.hasToken == true || settings?.preferences.ai.provider == .compatible })),
            chat: chat,
            speaker: RoutingSynthesizer(
                apple: AppleSpeechSynthesizer(),
                openAI: OpenAISynthesizer(settings: settings),
                engine: { [weak settings] in settings?.preferences.features.voiceEngine ?? .openAI }),
            speaksReplies: { [weak settings] in settings?.preferences.features.speakReplies ?? false },
            language: { [weak settings] in settings?.preferences.features.dictationLanguage.nilIfEmpty })

        // Adapters.
        let window = NotchWindowController(state: state,
                                           settings: settings,
                                           chat: chat,
                                           modules: [ChatModule(session: chat, conversation: conversation), TeleprompterModule(session: teleprompter)])
        let interactor = NotchInteractor(state: state,
                                         panel: window,
                                         monitors: NSEventDismissalMonitor(),
                                         scheduler: TaskScheduler())
        let settingsWindow = SettingsWindowController { onPaneChange in
            AnyView(SettingsView(settings: settings,
                                 catalog: client,
                                 initialPane: SettingsPane(argument: debug.pane),
                                 onPaneChange: onPaneChange))
        }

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
        settings.onChange = { [weak interactor, weak window, weak self] in
            interactor?.apply($0)
            if let self { self.pushKeys.key = $0.features.dictation ? $0.features.pushToTalk : .off }
            window?.setHiddenFromCapture($0.features.hideFromScreenSharing)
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

        window.show()
        self.window = window
        self.interactor = interactor
        self.settingsWindow = settingsWindow

        runDebugScript(debug, interactor: interactor, chat: chat, teleprompter: teleprompter)
        // First launch: show the settings so the user can add an API key.
        let firstRun = settings.consumeFirstRun()
        if debug.openSettings || firstRun {
            settingsWindow.show()
            // Without an Edit menu, ⌘V into the API key field would not paste.
            NSLog("Main menu: %@", (NSApp.mainMenu?.items.map(\.title) ?? []).joined(separator: " | "))
        }
    }

    /// Opening Freya again (Finder, Spotlight, `open`) opens the settings: an agent app has no
    /// Dock icon or menu bar to click, so this is the way in besides the gear.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        interactor?.collapse()
        settingsWindow?.show()
        return false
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
