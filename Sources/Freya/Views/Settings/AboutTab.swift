import SwiftUI
import AppKit

struct AboutTab: View {
    let settings: AppSettings

    @State private var confirmingReset = false

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "Version \(short) (\(build))"
    }

    var body: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 8)

            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
                .accessibilityHidden(true)

            VStack(spacing: 4) {
                Text("Freya").font(.title.weight(.semibold))
                Text(version).font(.callout).foregroundStyle(.secondary)
            }

            Text("An AI assistant that lives in your Mac's notch.")
                .multilineTextAlignment(.center)

            Text("Built with Swift, SwiftUI and AppKit. No third-party dependencies.\nYour API key stays in the Keychain.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Spacer()

            HStack {
                Button("Reset all settings…") { confirmingReset = true }
                Spacer()
                Button("Quit Freya") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .padding(20)
        .confirmationDialog("Reset all settings?", isPresented: $confirmingReset) {
            Button("Reset", role: .destructive) { settings.reset() }
                .keyboardShortcut(.defaultAction)
        } message: {
            Text("Preferences go back to their defaults. Your API key is not removed.")
        }
    }
}
