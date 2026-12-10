import SwiftUI

/// Assistant instructions, appearance and timings. All changes apply immediately.
struct PersonalizationTab: View {
    let settings: AppSettings

    var body: some View {
        Form {
            Section("Assistant") {
                TextEditor(text: settings.binding(\.personalization.assistantInstructions))
                    .font(.body)
                    .frame(height: 84)
                HStack {
                    Text("Sent with every request as the system prompt.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset") {
                        settings.update { $0.personalization.assistantInstructions = Personalization.defaultInstructions }
                    }
                    .disabled(settings.preferences.personalization.assistantInstructions == Personalization.defaultInstructions)
                }
                Picker("Reply language", selection: settings.binding(\.personalization.language)) {
                    ForEach(Personalization.ResponseLanguage.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Text("Added to the system prompt. Automatic follows the language you write in.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Appearance") {
                Picker("Theme", selection: settings.binding(\.personalization.appearance)) {
                    ForEach(Personalization.Appearance.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Text size", selection: settings.binding(\.personalization.textSize)) {
                    ForEach(Personalization.TextSize.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Panel size", selection: settings.binding(\.personalization.panelSize)) {
                    ForEach(Personalization.PanelSize.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            Section("Timing") {
                LabeledContent("Hover delay") {
                    HStack {
                        Slider(value: settings.doubleBinding(\.personalization.hoverDelayMs), in: 50...600, step: 10)
                        Text("\(settings.preferences.personalization.hoverDelayMs) ms")
                            .monospacedDigit().frame(width: 64, alignment: .trailing)
                    }
                }
                .disabled(!settings.preferences.features.hoverToExpand)

                LabeledContent("Auto-collapse after") {
                    HStack {
                        Slider(value: settings.binding(\.personalization.autoCollapseSeconds), in: 0.5...5, step: 0.5)
                        Text(String(format: "%.1f s", settings.preferences.personalization.autoCollapseSeconds))
                            .monospacedDigit().frame(width: 64, alignment: .trailing)
                    }
                }
                .disabled(!settings.preferences.features.autoCollapse)
            }
        }
        .formStyle(.grouped)
    }

    private func swatch(_ option: Personalization.DotColor) -> some View {
        let selected = settings.preferences.personalization.dotColor == option
        return Button {
            settings.update { $0.personalization.dotColor = option }
        } label: {
            Circle()
                .fill(option.color)
                .frame(width: 16, height: 16)
                .overlay(Circle().strokeBorder(.primary.opacity(selected ? 0.9 : 0.15), lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.plain)
        .help(option.label)
        .accessibilityLabel(option.label)
    }
}
