import SwiftUI

/// The first module: a prompt bar with a transcript.
struct ChatModule: NotchModule {
    let session: ChatSession
    let conversation: ConversationSession

    let mode = NotchMode.chat
    let symbol = "bubble.left.fill"
    let title = "Chat"

    func makeView() -> AnyView {
        AnyView(ChatModuleView(session: session, conversation: conversation))
    }
}

struct ChatModuleView: View {
    let session: ChatSession
    let conversation: ConversationSession

    @Environment(\.notchSetInteraction) private var setInteraction
    @Environment(AppSettings.self) private var settings
    @State private var draft = ""
    @FocusState private var inputFocused: Bool

    private enum Style {
        static let bottomAnchor = "bottom"
        static let fieldHeight: CGFloat = 32
    }

    var body: some View {
        VStack(spacing: 10) {
            transcript
            inputBar
        }
        .padding(.top, 6)
        .onAppear {
            guard settings.preferences.features.autoFocusInput else { return }
            // Focus on the next runloop turn, once the panel has become key.
            DispatchQueue.main.async { inputFocused = true }
        }
        // A half-written prompt or a pending reply keeps the notch from auto-collapsing. Bare focus
        // doesn't: the field is focused on every expand, which would pin the panel open.
        .onChange(of: draft.isEmpty) { _, _ in reportInteraction() }
        .onChange(of: session.isBusy) { _, _ in reportInteraction() }
        // A voice conversation keeps the notch open until the user ends it.
        .onChange(of: conversation.isActive) { _, _ in reportInteraction() }
        // The chat is on screen, so a new reply (or error) counts as seen.
        .onAppear {
            session.markSeen()
            reportInteraction() // a push-to-talk conversation may have started before this view existed
        }
        .onChange(of: session.dotState) { _, state in
            if state == .attention { session.markSeen() }
        }
        // Words appear in the field while the user talks; once sent, the field clears.
        .onChange(of: conversation.transcript) { _, text in
            if conversation.phase == .listening { draft = text }
        }
        .onChange(of: conversation.phase) { _, phase in
            if phase == .thinking { draft = "" }
        }
        // Leaving the chat (another mode, or the notch closing) ends the conversation and the mic.
        .onDisappear { conversation.stop() }
    }

    private var fontSize: CGFloat { settings.preferences.personalization.textSize.points }

    private func reportInteraction() {
        setInteraction(!draft.isEmpty || session.isBusy || conversation.isActive ? .active : .none)
    }

    // MARK: - Transcript

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(session.messages) { MessageRow(message: $0, fontSize: fontSize) }
                    if session.isWaitingForReply { thinkingRow }
                    Color.clear.frame(height: 1).id(Style.bottomAnchor)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
            .overlay {
                if session.messages.isEmpty {
                    Text("Ask Freya anything")
                        .font(.system(size: fontSize))
                        .foregroundStyle(.white.opacity(0.35))
                }
            }
            .onAppear { scrollToBottom(proxy, animated: false) }
            .onChange(of: session.messages.count) { scrollToBottom(proxy) }
            .onChange(of: session.messages.last?.text) { scrollToBottom(proxy, animated: false) }
            .onChange(of: session.isWaitingForReply) { scrollToBottom(proxy) }
        }
    }

    /// Waits one runloop turn so the new row is laid out before scrolling to the anchor below it.
    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool = true) {
        DispatchQueue.main.async {
            if animated {
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(Style.bottomAnchor, anchor: .bottom) }
            } else {
                proxy.scrollTo(Style.bottomAnchor, anchor: .bottom)
            }
        }
    }

    /// Shown from the moment the prompt is sent until the first words of the reply arrive.
    private var thinkingRow: some View {
        HStack(spacing: 8) {
            ThinkingDots(animated: settings.preferences.features.animateStatusDot)
                .fixedSize() // keep its natural size so the text sits right next to the dots
            Text("Thinking…")
                .font(.system(size: fontSize))
                .foregroundStyle(.white.opacity(0.45))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Waiting for the reply")
    }

    // MARK: - Input

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !session.isBusy
    }

    private var inputBar: some View {
        HStack(spacing: 8) {
            TextField(placeholder, text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: fontSize + 1))
                .foregroundStyle(.white)
                .focused($inputFocused)
                .onSubmit(send)

            if settings.preferences.features.dictation { micButton }

            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.white.opacity(canSend ? 0.9 : 0.25))
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel("Send")
        }
        .padding(.horizontal, 10)
        .frame(height: Style.fieldHeight)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var placeholder: String {
        switch conversation.phase {
        case .idle: conversation.errorMessage ?? "Ask Freya…"
        case .listening: conversation.isTranscribing ? "Transcribing…" : "Listening…"
        case .thinking: "Thinking…"
        case .speaking: conversation.canBargeIn ? "Speak to interrupt" : "Speaking…"
        }
    }

    /// While Freya speaks, the button only cuts her audio and listens again; otherwise it starts or ends the conversation.
    private func stopOrToggle() {
        if conversation.phase == .speaking, conversation.canBargeIn { conversation.skipSpeech() } else { conversation.toggle() }
    }

    /// Starts or ends the voice conversation.
    private var micButton: some View {
        let active = conversation.isActive
        return Button { stopOrToggle() } label: {
            Image(systemName: active ? "stop.circle.fill" : "mic.fill")
                .font(.system(size: active ? 18 : 14))
                .foregroundStyle(active ? Color.green : .white.opacity(0.6))
                .frame(width: 22, height: 22)
                .symbolEffect(.pulse, isActive: conversation.phase == .listening)
        }
        .buttonStyle(.plain)
        .help(conversation.phase == .speaking && conversation.canBargeIn ? "Stop speaking and listen"
              : active ? "End the conversation" : "Talk to Freya")
        .accessibilityLabel(active ? "End the conversation" : "Start a voice conversation")
    }

    private func send() {
        guard canSend else { return }
        let text = draft
        draft = ""
        Task { await session.send(text) }
    }
}

private struct MessageRow: View {
    let message: ChatMessage
    let fontSize: CGFloat

    var body: some View {
        switch message.role {
        case .user:
            Text(message.text)
                .font(.system(size: fontSize))
                .foregroundStyle(.white)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .trailing)
        case .assistant:
            Text(MarkdownText.attributed(message.text))
                .font(.system(size: fontSize))
                .foregroundStyle(.white.opacity(0.85))
                .frame(maxWidth: .infinity, alignment: .leading)
        case .error:
            Text(message.text)
                .font(.system(size: fontSize))
                .foregroundStyle(.red.opacity(0.85))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
