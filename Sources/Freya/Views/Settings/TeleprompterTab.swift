import SwiftUI

/// Teleprompter reading preferences. The script itself is written in the notch.
struct TeleprompterTab: View {
    let settings: AppSettings

    private var config: TeleprompterConfig { settings.preferences.teleprompter }

    var body: some View {
        Form {
            Section("In the notch") {
                Toggle("Teleprompter mode", isOn: settings.binding(\.features.teleprompter))
                Picker("AI replies", selection: settings.binding(\.features.teleprompterReplies)) {
                    Text("Leave in the chat").tag(ReplyAction.off)
                    Text("Open in the teleprompter").tag(ReplyAction.automatic)
                }
                .disabled(!settings.preferences.features.teleprompter)
                Toggle("Keep open until I close it", isOn: settings.binding(\.features.teleprompterStaysOpen))
                    .disabled(!settings.preferences.features.teleprompter)
            }

            Section("Reading") {
                LabeledContent("Text size") {
                    HStack {
                        Slider(value: settings.binding(\.teleprompter.fontSize), in: TeleprompterConfig.fontSizeRange, step: 2)
                        Text("\(Int(config.fontSize)) pt").monospacedDigit().frame(width: 64, alignment: .trailing)
                    }
                }
                LabeledContent("Speed") {
                    HStack {
                        Slider(value: settings.binding(\.teleprompter.speed), in: TeleprompterConfig.speedRange, step: TeleprompterConfig.speedStep)
                        Text(String(format: "%.2g×", config.speed)).monospacedDigit().frame(width: 64, alignment: .trailing)
                    }
                }
                LabeledContent("Start delay") {
                    HStack {
                        Slider(value: settings.binding(\.teleprompter.startDelay), in: TeleprompterConfig.startDelayRange,
                               step: TeleprompterConfig.startDelayStep)
                        Text(config.startDelay == 0 ? "None" : String(format: "%.1f s", config.startDelay))
                            .monospacedDigit().frame(width: 64, alignment: .trailing)
                    }
                }
            }

            Section {
                Text("Write or paste your script in the notch: open it and choose the teleprompter with the icon next to the camera. While reading, Space plays or pauses, the up and down arrows change the speed, and Escape closes the notch.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("The start delay is the pause between pressing play and the text beginning to move; the line being read stays at the vertical centre.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
