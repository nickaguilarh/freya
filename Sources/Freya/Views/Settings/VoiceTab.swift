import SwiftUI
import AppKit

/// Voice input (speech to text) for the chat. Configured here, not in each conversation.
struct VoiceTab: View {
    let settings: AppSettings
    let voiceModel: VoiceModelStatus
    /// Speaks a sample phrase with the engine and voice currently selected.
    let testVoice: (_ text: String, _ language: String?) -> Void

    private static let languages: [(id: String, name: String)] = [
        ("", "System language"), ("es-ES", "Español (España)"), ("es-MX", "Español (México)"),
        ("en-US", "English (US)"), ("en-GB", "English (UK)"), ("pt-BR", "Português (Brasil)"),
        ("fr-FR", "Français"), ("de-DE", "Deutsch"), ("it-IT", "Italiano"),
    ]

    var body: some View {
        Form {
            voiceSection
            Section("Listening") {
                Picker("Speech recognition", selection: settings.binding(\.features.voiceEngine)) {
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
                Text(settings.preferences.features.voiceEngine == .openAI
                     ? "Uses the provider and key from the AI tab. Each phrase is sent to the server to be transcribed, and costs per use. Needs only the microphone permission."
                     : "Runs on this Mac. Needs the microphone and Speech Recognition permissions, and Dictation turned on in System Settings ▸ Keyboard.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Voice conversation", isOn: settings.binding(\.features.dictation))
                Toggle("Read replies aloud", isOn: settings.binding(\.features.speakReplies))
                    .disabled(!settings.preferences.features.dictation)
                Toggle("Interrupt by speaking", isOn: settings.binding(\.features.voiceBargeIn))
                    .disabled(!settings.preferences.features.dictation || !settings.preferences.features.speakReplies)
                Text("While Freya speaks, talk over her and she stops and listens. "
                     + "With speakers, turn it off if she interrupts herself.")
                    .font(.caption).foregroundStyle(.secondary)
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

    /// Who speaks the replies, which Kokoro voice, the model download and a test button.
    private var voiceSection: some View {
        let features = settings.preferences.features
        return Section("Freya's voice") {
            Picker("Voice engine", selection: settings.binding(\.features.speechVoice)) {
                Text("Kokoro (local, free)").tag(SpeechVoiceEngine.kokoro)
                Text("OpenAI (needs your API key)").tag(SpeechVoiceEngine.openAI)
                Text("Apple (on this Mac)").tag(SpeechVoiceEngine.apple)
            }
            switch features.speechVoice {
            case .kokoro:
                Picker("Kokoro voice", selection: settings.binding(\.features.kokoroVoice)) {
                    Text("Automatic (by language)").tag("")
                    ForEach(KokoroVoices.all, id: \.id) { Text($0.name).tag($0.id) }
                }
                modelRow
                Text("Kokoro runs on this Mac with no API key. The model is downloaded once (several hundred MB); "
                     + "until it is ready, Freya speaks with the Apple voice.")
                    .font(.caption).foregroundStyle(.secondary)
            case .openAI:
                Picker("OpenAI voice", selection: settings.binding(\.features.openAIVoice)) {
                    ForEach(["alloy", "echo", "fable", "onyx", "nova", "shimmer"], id: \.self) { Text($0.capitalized).tag($0) }
                }
                TextField("Style", text: settings.binding(\.features.openAIStyle),
                          prompt: Text("e.g. calm, warm and a little playful"))
                Text("Uses the provider and key from the AI tab (model gpt-4o-mini-tts). Replies are sent to the server and cost per use.")
                    .font(.caption).foregroundStyle(.secondary)
            case .apple:
                Text("Uses the best female voice installed for the language. "
                     + "Better voices can be downloaded in System Settings ▸ Accessibility ▸ Spoken Content.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            LabeledContent("Speed") {
                HStack {
                    Slider(value: settings.binding(\.features.voiceSpeed), in: VoiceTuning.speedRange, step: 0.05)
                        .frame(width: 160)
                    Text("\(features.voiceSpeed, specifier: "%.2f")×").monospacedDigit()
                }
            }
            if features.speechVoice != .openAI {
                LabeledContent("Pitch") {
                    HStack {
                        Slider(value: settings.binding(\.features.voicePitch), in: VoiceTuning.pitchRange, step: 0.5)
                            .frame(width: 160)
                        Text("\(features.voicePitch, specifier: "%+.1f") st").monospacedDigit()
                    }
                }
            }
            LabeledContent("Try it") {
                Button("Test voice") {
                    let language = features.dictationLanguage
                    testVoice(Self.sample(for: language), language.isEmpty ? nil : language)
                }
            }
        }
    }

    @ViewBuilder
    private var modelRow: some View {
        LabeledContent("Model") {
            switch voiceModel.state {
            case .notDownloaded:
                Button("Download") { voiceModel.download() }
            case .downloading(let progress):
                HStack(spacing: 8) {
                    if let progress {
                        ProgressView(value: progress).frame(width: 120)
                        Text("Downloading \(Int(progress * 100))%").monospacedDigit().foregroundStyle(.secondary)
                    } else {
                        ProgressView().controlSize(.small)
                        Text("Preparing…").foregroundStyle(.secondary)
                    }
                }
            case .ready:
                Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .failed(let message):
                HStack(spacing: 8) {
                    Text(message).font(.caption).foregroundStyle(.red).lineLimit(2)
                    Button("Retry") { voiceModel.download() }
                }
            }
        }
    }

    private static func sample(for language: String) -> String {
        let spanish = (language.isEmpty ? Locale.current.identifier : language).lowercased().hasPrefix("es")
        return spanish ? "Hola, soy Freya. Así suena mi voz."
            : "Hi, I'm Freya. This is how my voice sounds."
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
