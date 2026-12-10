import AppKit
import SwiftUI

/// Calendar: enable, grant access and an explanation of what Freya reads and creates.
struct CalendarIntegrationCard: View {
    let settings: AppSettings
    let status: () -> CalendarAccess
    let requestAccess: () async -> Bool

    @State private var access = CalendarAccess.notDetermined
    @State private var isRequesting = false

    private var isEnabled: Bool { settings.preferences.features.calendar }

    var body: some View {
        IntegrationCard(symbol: "calendar", title: "Calendar", isEnabled: settings.binding(\.features.calendar)) {
            VStack(alignment: .leading, spacing: 12) {
                accessRow
                Text("Freya reads your events (title, time, location and notes) so the assistant can tell you what is on your day, "
                     + "and creates events when you ask, for example to block time for a card. It never edits or deletes existing events.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if access == .denied {
                    Text("Access is off. Allow Freya under System Settings > Privacy & Security > Calendars, then come back.")
                        .font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open System Settings", action: openPrivacySettings)
                }
            }
            .disabled(!isEnabled)
            .opacity(isEnabled ? 1 : 0.5)
        }
        .onAppear { access = status() }
        .onChange(of: isEnabled) { _, _ in access = status() }
    }

    private var accessRow: some View {
        HStack {
            switch access {
            case .granted:
                Label("Access granted", systemImage: "checkmark.seal.fill").font(.caption).foregroundStyle(.green)
            case .denied:
                Label("Access denied", systemImage: "xmark.octagon.fill").font(.caption).foregroundStyle(.red)
            case .notDetermined:
                Label("Access not requested yet", systemImage: "questionmark.circle").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if isRequesting {
                ProgressView().controlSize(.small)
            }
            if access == .notDetermined {
                Button("Grant access") {
                    isRequesting = true
                    Task {
                        _ = await requestAccess()
                        access = status()
                        isRequesting = false
                    }
                }
                .disabled(isRequesting)
            }
        }
    }

    private func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
    }
}
