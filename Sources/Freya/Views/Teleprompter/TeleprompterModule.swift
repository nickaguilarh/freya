import SwiftUI

/// Teleprompter: write or paste a script, then read it as it scrolls just below the camera, so you
/// look at the lens while you speak.
struct TeleprompterModule: NotchModule {
    let session: TeleprompterSession

    let mode = NotchMode.teleprompter
    let symbol = "text.alignleft"
    let title = "Teleprompter"

    func makeView() -> AnyView {
        AnyView(TeleprompterModuleView(session: session))
    }
}

struct TeleprompterModuleView: View {
    let session: TeleprompterSession

    @Environment(AppSettings.self) private var settings
    @Environment(\.notchSetInteraction) private var setInteraction
    @State private var script = ""
    @FocusState private var editorFocused: Bool
    @FocusState private var promptFocused: Bool

    private var config: TeleprompterConfig { settings.preferences.teleprompter }

    var body: some View {
        Group {
            if session.isPrompting { prompter } else { editor }
        }
        .onAppear {
            script = config.script
            // The session may already be reading (a reply opened it), so no change event will come.
            reportInteraction()
        }
        .onChange(of: session.isPrompting) { _, prompting in
            reportInteraction()
            if prompting { DispatchQueue.main.async { promptFocused = true } }
        }
        .onChange(of: editorFocused) { _, _ in reportInteraction() }
        .onDisappear {
            session.pauseBecauseHidden()
        }
    }

    /// The teleprompter stays open until the user closes it (Esc, or the flag turned off). Outside
    /// clicks and the pointer leaving don't collapse it, whether reading or editing.
    private func reportInteraction() {
        if settings.preferences.features.teleprompterStaysOpen {
            setInteraction(.pinned)
        } else if session.isPrompting {
            setInteraction(.active)
        } else {
            setInteraction(editorFocused ? .active : .none)
        }
    }

    // MARK: - Editor

    private var editor: some View {
        VStack(spacing: 10) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $script)
                    .scrollContentBackground(.hidden)
                    .font(.system(size: 13))
                    .foregroundStyle(.white)
                    .focused($editorFocused)
                    .padding(6)
                    .onChange(of: script) { _, text in settings.update { $0.teleprompter.script = text } }

                if script.isEmpty {
                    Text("Write or paste your script…")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.35))
                        .padding(.horizontal, 11).padding(.vertical, 14)
                        .allowsHitTesting(false)
                }
            }
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            HStack {
                Text("\(session.wordCount) words")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.4))
                Spacer()
                Button {
                    editorFocused = false
                    session.start()
                } label: {
                    Label("Start", systemImage: "play.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(.white.opacity(session.canStart ? 0.92 : 0.25), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!session.canStart)
            }
        }
        .padding(.top, 6)
    }

    // MARK: - Prompter

    private var prompter: some View {
        VStack(spacing: 8) {
            TeleprompterScroller(text: config.script,
                                 fontSize: config.fontSize,
                                 pointsPerSecond: config.pointsPerSecond,
                                 isPlaying: session.isPlaying,
                                 restartCount: session.restartCount,
                                 initialOffset: session.offset,
                                 onOffsetChange: { session.record(offset: $0) },
                                 onFinished: { session.finish() })

            controls
        }
        .focusable()
        .focusEffectDisabled()
        .focused($promptFocused)
        // Keyboard: space plays/pauses, up/down change the speed, left restarts.
        .onKeyPress(.space) { session.togglePlay(); return .handled }
        .onKeyPress(.upArrow) { session.changeSpeed(by: 1); return .handled }
        .onKeyPress(.downArrow) { session.changeSpeed(by: -1); return .handled }
        .onKeyPress(.leftArrow) { session.restart(); return .handled }
    }

    private var controls: some View {
        HStack(spacing: 14) {
            control("arrow.counterclockwise", label: "Restart") { session.restart() }
            control(session.isFinished ? "arrow.counterclockwise.circle.fill" : (session.isRunning ? "pause.fill" : "play.fill"),
                    label: session.isRunning ? "Pause" : "Play", size: 15) { session.togglePlay() }

            HStack(spacing: 6) {
                control("minus", label: "Slower") { session.changeSpeed(by: -1) }
                Text(String(format: "%.2g×", config.speed))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(minWidth: 34)
                control("plus", label: "Faster") { session.changeSpeed(by: 1) }
            }

            Spacer()
            if session.isWaiting {
                Text("Starting…")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.6))
            }
            control("pencil", label: "Edit script") { session.edit() }
        }
        .frame(height: 24)
    }

    private func control(_ symbol: String, label: String, size: CGFloat = 12, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}
