import SwiftUI

/// Main-window content for the Integrations section: a list of cards, one per service.
struct IntegrationsView: View {
    let settings: AppSettings
    let externalAccess: ExternalAccessStatus
    let share: SlackShareSession
    /// Validates the Slack token and returns the workspace. Throws with a readable message on failure.
    let checkConnection: () async throws -> SlackWorkspace
    /// Posts the selected board's summary to the configured channel.
    let onShareBoardSummary: () async -> Void

    init(settings: AppSettings,
         externalAccess: ExternalAccessStatus,
         share: SlackShareSession,
         checkConnection: @escaping () async throws -> SlackWorkspace,
         onShareBoardSummary: @escaping () async -> Void) {
        self.settings = settings
        self.externalAccess = externalAccess
        self.share = share
        self.checkConnection = checkConnection
        self.onShareBoardSummary = onShareBoardSummary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Integrations")
                .font(.system(size: 17, weight: .bold))
                .padding(.horizontal, 16)
                .padding(.top, 38)
                .padding(.bottom, 12)

            ScrollView {
                VStack(spacing: 12) {
                    SlackIntegrationCard(settings: settings,
                                         share: share,
                                         checkConnection: checkConnection,
                                         onShareBoardSummary: onShareBoardSummary)
                    MCPIntegrationCard(settings: settings, status: externalAccess)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
