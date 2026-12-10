import SwiftUI

/// Due-date reminders for board cards: a notification at a set time on the due day.
struct RemindersTab: View {
    let settings: AppSettings
    /// Shows a sample notification so the user can check permission and sound.
    let sendTest: () -> Void

    private var config: RemindersConfig { settings.preferences.reminders }

    private var time: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(bySettingHour: config.hour, minute: config.minute, second: 0, of: Date()) ?? Date()
            },
            set: { newValue in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: newValue)
                settings.update {
                    $0.reminders.hour = parts.hour ?? 9
                    $0.reminders.minute = parts.minute ?? 0
                }
            }
        )
    }

    var body: some View {
        Form {
            Section("Due dates") {
                Toggle("Remind me about cards that are due", isOn: settings.binding(\.reminders.enabled))
                DatePicker("Time of day", selection: time, displayedComponents: .hourAndMinute)
                    .disabled(!config.enabled)
                Toggle("Also remind me the day before", isOn: settings.binding(\.reminders.remindDayBefore))
                    .disabled(!config.enabled)
            }

            Section {
                Button("Send test notification", action: sendTest)
            }

            Section {
                Text("Freya sends one notification per day listing the cards due, and one for cards already overdue. "
                     + "Cards in a column marked as done are never included. "
                     + "If notifications do not appear, allow Freya in System Settings > Notifications.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
