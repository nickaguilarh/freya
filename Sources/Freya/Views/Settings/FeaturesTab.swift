import SwiftUI

/// Feature flags. Each one changes behavior immediately, no restart.
struct FeaturesTab: View {
    let settings: AppSettings

    var body: some View {
        Form {
            Section("Main window") {
                flag("Open the main window", "Show the board and chat history on launch and on reopen. Off opens the settings.", \.features.mainWindow)
            }

            Section("Notch") {
                flag("Expand on hover", "Hovering the notch opens it. A click always does.", \.features.hoverToExpand)
                flag("Collapse automatically", "Close the notch shortly after the pointer leaves.", \.features.autoCollapse)
                flag("Show status dot", "A small dot next to the camera while collapsed.", \.features.showStatusDot)
                flag("Animate status dot", "Pulse while the assistant is thinking. Free of CPU cost.", \.features.animateStatusDot)
                    .disabled(!settings.preferences.features.showStatusDot)
            }

            Section("Privacy") {
                flag("Hide from screen sharing", "The notch doesn't appear in screen sharing, recordings or screenshots. You still see it and it works the same.", \.features.hideFromScreenSharing)
            }

            Section("Chat") {
                flag("Focus the prompt on open", "Start typing as soon as the notch expands.", \.features.autoFocusInput)
                flag("Remember automation runs", "When an automation delivers to the chat, keep how it got its answer (instructions and tool calls) so you can ask follow-up questions.", \.features.automationChatContext)
                flag("Chat memory", "Lets the assistant look in your saved chats when the answer is not in the conversation. Read-only.", \.features.chatMemory)
                flag("Stream replies", "Show the reply as it arrives instead of all at once.", \.features.streamReplies)
            }
        }
        .formStyle(.grouped)
    }

    private func flag(_ title: String, _ detail: String, _ keyPath: WritableKeyPath<Preferences, Bool>) -> some View {
        Toggle(isOn: settings.binding(keyPath)) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .toggleStyle(.switch)
    }
}
