import SwiftUI

/// Main-window content for the Integrations section: a list of cards, one per service.
struct IntegrationsView: View {
    let settings: AppSettings
    let externalAccess: ExternalAccessStatus
    let mcpClient: MCPClientSession
    let calendarStatus: () -> CalendarAccess
    let requestCalendarAccess: () async -> Bool
    let share: SlackShareSession
    /// Posts the selected board's summary to the configured channel.
    let onShareBoardSummary: () async -> Void

    init(settings: AppSettings,
         externalAccess: ExternalAccessStatus,
         mcpClient: MCPClientSession,
         calendarStatus: @escaping () -> CalendarAccess,
         requestCalendarAccess: @escaping () async -> Bool,
         share: SlackShareSession,
         onShareBoardSummary: @escaping () async -> Void) {
        self.settings = settings
        self.externalAccess = externalAccess
        self.mcpClient = mcpClient
        self.calendarStatus = calendarStatus
        self.requestCalendarAccess = requestCalendarAccess
        self.share = share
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
                    MCPIntegrationCard(settings: settings, status: externalAccess)
                    MCPServersCard(settings: settings, session: mcpClient, share: share, onShareBoardSummary: onShareBoardSummary)
                    CalendarIntegrationCard(settings: settings, status: calendarStatus, requestAccess: requestCalendarAccess)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
