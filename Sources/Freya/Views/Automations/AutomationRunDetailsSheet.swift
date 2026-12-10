import AppKit
import SwiftUI

/// Shows how the last run of an automation went: the instructions, the tools it had (and the ones the policy
/// hid), every tool call with its result, and the outcome. "Ask in chat" opens the notch chat with that context.
struct AutomationRunDetailsSheet: View {
    let trace: AutomationRunTrace
    let onContinueInChat: (AutomationRunTrace) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Run details").font(.title3.weight(.semibold))
                    Text("\(trace.title) · \(trace.startedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 22).padding(.vertical, 14)
            .background(Theme.panel)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !trace.hiddenTools.isEmpty && trace.steps.isEmpty { hiddenWarning }
                    ForEach(trace.steps.indices, id: \.self) { index in
                        if trace.steps[index].blocked { blockedWarning(trace.steps[index]) }
                    }
                    Text(trace.report())
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .cardStyle()
                }
                .padding(.horizontal, 22).padding(.vertical, 18)
            }
            Divider()
            HStack {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(trace.report(maxResult: 20000), forType: .string)
                }
                Spacer()
                Button("Ask in chat") {
                    onContinueInChat(trace)
                    dismiss()
                }
                .help("Open the chat with this run as context, to ask follow-up questions")
                Button("Close") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(14)
            .background(Theme.panel)
        }
        .frame(width: 640, height: 600)
        .background(Theme.window)
    }

    private var hiddenWarning: some View {
        Label("The model called no tools, and \(trace.hiddenTools.count) were hidden by the "
              + "\(trace.policy == .readOnly ? "read-only policy" : "policy"). If what it needs is in the hidden list, allow all "
              + "tools in this automation.", systemImage: "exclamationmark.triangle.fill")
            .font(.caption).foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func blockedWarning(_ step: AutomationRunTrace.Step) -> some View {
        Label("It tried to call \(step.name), which was not available in this run.", systemImage: "nosign")
            .font(.caption).foregroundStyle(.orange)
    }
}
