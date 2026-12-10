import SwiftUI
import AppKit

/// Voice input (speech to text) for the chat. Configured here, not in each conversation.
struct VoiceTab: View {
    let settings: AppSettings

    private static let languages: [(id: String, name: String)] = [
        ("", "System language"), ("es-ES", "Español (España)"), ("es-MX", "Español (México)"),
        ("en-US", "English (US)"), ("en-GB", "English (UK)"), ("pt-BR", "Português (Brasil)"),
        ("fr-FR", "Français"), ("de-DE", "Deutsch"), ("it-IT", "Italiano"),
    ]

    var body: some View {
        Form {
            Section("Engine") {
                Picker("Speech engine", selection: settings.binding(\.features.voiceEngine)) {
                    Text("OpenAI (needs your API key)").tag(VoiceEngine.openAI)
                    Text("Apple (on this Mac)").tag(VoiceEngine.apple)
                }
                .disabled(!settings.preferences.features.dictation)
                LabeledContent("Pause before sending") {
                    HStack {
                        Slider(value: settings.binding(\.features.dictationPause), in: 1...6, step: 0.5)
                            .frame(width: 160)
                        Text("\(settings.preferences.features.dictationPause, specifier: "%.1f") s").monospacedDigit()
                    }
                }
                .disabled(!settings.preferences.features.dictation)
                if settings.preferences.features.voiceEngine == .openAI {
                    Picker("OpenAI voice", selection: settings.binding(\.features.openAIVoice)) {
                        ForEach(["alloy", "echo", "fable", "onyx", "nova", "shimmer"], id: \.self) { Text($0.capitalized).tag($0) }
                    }
                }
                Text(settings.preferences.features.voiceEngine == .openAI
                     ? "Uses the provider and key from the AI tab. Each phrase is sent to the server to be transcribed (and replies to be spoken), and costs per use. Needs only the microphone permission."
                     : "Runs on this Mac. Needs the microphone and Speech Recognition permissions, and Dictation turned on in System Settings ▸ Keyboard.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Voice conversation", isOn: settings.binding(\.features.dictation))
                Toggle("Read replies aloud", isOn: settings.binding(\.features.speakReplies))
                    .disabled(!settings.preferences.features.dictation)
                Picker("Language", selection: settings.binding(\.features.dictationLanguage)) {
                    ForEach(Self.languages, id: \.id) { Text($0.name).tag($0.id) }
                }
                .disabled(!settings.preferences.features.dictation)
            }
            Section("Shortcut") {
                Picker("Hold to talk", selection: settings.binding(\.features.pushToTalk)) {
                    Text("Off").tag(PushToTalkKey.off)
                    Text("Right ⌥ Option").tag(PushToTalkKey.rightOption)
                    Text("Right ⌘ Command").tag(PushToTalkKey.rightCommand)
                }
                .disabled(!settings.preferences.features.dictation)
                Text("Hold the key from any app, even with the notch closed: Freya opens and listens. Release to send; it answers once. macOS may ask for Input Monitoring access the first time.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Permissions") {
                permission("Microphone", "Privacy_Microphone")
                if settings.preferences.features.voiceEngine == .apple {
                    permission("Speech Recognition", "Privacy_SpeechRecognition")
                }
                permission("Input Monitoring (hold-to-talk key)", "Privacy_ListenEvent")
                Text("If Freya isn't in a list, press + and add it from the Applications folder.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Text("Press the microphone in the chat to start a conversation: Freya listens, sends what you said when you fall silent, answers, and listens again. Press it again to end. The microphone is on only while listening.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    /// Opens a pane of System Settings ▸ Privacy & Security.
    private func permission(_ title: String, _ pane: String) -> some View {
        LabeledContent(title) {
            Button("Open…") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }
}
