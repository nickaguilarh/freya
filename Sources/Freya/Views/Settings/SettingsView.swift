import SwiftUI

/// The areas of the settings, shown as the sidebar.
enum SettingsPane: String, CaseIterable, Identifiable {
    case ai, personalization, teleprompter, voice, reminders, storage, features, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ai: "AI"
        case .personalization: "Personalization"
        case .teleprompter: "Teleprompter"
        case .voice: "Voice"
        case .reminders: "Reminders"
        case .storage: "Storage"
        case .features: "Features"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .ai: "sparkles"
        case .personalization: "paintbrush.fill"
        case .teleprompter: "text.alignleft"
        case .voice: "mic.fill"
        case .reminders: "bell.badge.fill"
        case .storage: "externaldrive.fill"
        case .features: "switch.2"
        case .about: "info.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .ai: .purple
        case .personalization: .pink
        case .teleprompter: .teal
        case .voice: .red
        case .reminders: .yellow
        case .storage: .blue
        case .features: .orange
        case .about: .gray
        }
    }

    /// For the `--debug-pane=` launch argument.
    init(argument: String?) {
        self = argument.flatMap(SettingsPane.init(rawValue:)) ?? .ai
    }
}

/// Settings window content: a sidebar of panes and the selected pane's form, like System Settings.
struct SettingsView: View {
    let settings: AppSettings
    let catalog: ModelCatalogPort
    /// Opens the work database (syncing with Turso if configured) and throws when that fails.
    let checkStorage: () async throws -> Void
    /// Called with the selected pane, now and whenever it changes.
    let onPaneChange: (SettingsPane) -> Void
    /// Sends a sample reminder notification.
    let sendTestReminder: () -> Void
    /// State of the local voice model, and a way to speak a sample phrase.
    let voiceModel: VoiceModelStatus
    let testVoice: (String, String?) -> Void

    @State private var selection: SettingsPane

    init(settings: AppSettings, catalog: ModelCatalogPort, initialPane: SettingsPane = .ai,
         checkStorage: @escaping () async throws -> Void = {},
         onPaneChange: @escaping (SettingsPane) -> Void = { _ in },
         sendTestReminder: @escaping () -> Void = {},
         voiceModel: VoiceModelStatus,
         testVoice: @escaping (String, String?) -> Void) {
        self.settings = settings
        self.catalog = catalog
        self.checkStorage = checkStorage
        self.onPaneChange = onPaneChange
        self.sendTestReminder = sendTestReminder
        self.voiceModel = voiceModel
        self.testVoice = testVoice
        _selection = State(initialValue: initialPane)
    }

    var body: some View {
        NavigationSplitView {
            List(SettingsPane.allCases, selection: $selection) { pane in
                Label {
                    Text(pane.title)
                } icon: {
                    SidebarIcon(symbol: pane.symbol, tint: pane.tint)
                }
                .tag(pane)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 250)
        } detail: {
            detail
        }
        .environment(settings)
        .frame(minWidth: 700, minHeight: 460)
        .onChange(of: selection, initial: true) { _, pane in onPaneChange(pane) }
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .ai: AISettingsTab(settings: settings, catalog: catalog)
        case .personalization: PersonalizationTab(settings: settings)
        case .teleprompter: TeleprompterTab(settings: settings)
        case .voice: VoiceTab(settings: settings, voiceModel: voiceModel, testVoice: testVoice)
        case .reminders: RemindersTab(settings: settings, sendTest: sendTestReminder)
        case .storage: StorageSettingsView(settings: settings, checkConnection: checkStorage)
        case .features: FeaturesTab(settings: settings)
        case .about: AboutTab(settings: settings)
        }
    }
}

/// White symbol on a colored rounded square, as in System Settings.
private struct SidebarIcon: View {
    let symbol: String
    let tint: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}
