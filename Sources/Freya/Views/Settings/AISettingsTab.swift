import SwiftUI

/// Provider, model and API key. Works with OpenAI itself and any OpenAI-compatible server.
/// Once the key (or local URL) works, the model is picked from the provider's own list.
struct AISettingsTab: View {
    let settings: AppSettings
    let catalog: ModelCatalogPort

    @State private var tokenDraft = ""
    @State private var keyMessage: Message?
    @State private var models: [String] = []
    @State private var catalogState = CatalogState.idle

    private struct Message {
        let text: String
        let isError: Bool
    }

    private enum CatalogState: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    /// Anything that can change which models are available. A change restarts the fetch.
    private struct CatalogKey: Hashable {
        let provider: AIConfig.Provider
        let baseURL: String
        let hasToken: Bool
    }

    private var isCompatible: Bool { settings.preferences.ai.provider == .compatible }

    private var catalogKey: CatalogKey {
        CatalogKey(provider: settings.preferences.ai.provider, baseURL: settings.preferences.ai.baseURL, hasToken: settings.hasToken)
    }

    var body: some View {
        Form {
            providerSection
            keySection
            connectionSection
        }
        .formStyle(.grouped)
        .onAppear { settings.refreshTokenState() }
        // Loads the model list when the pane opens and whenever the provider, URL or key changes.
        .task(id: catalogKey) { await loadModels(manual: false) }
    }

    // MARK: Provider

    private var providerSection: some View {
        Section("Provider") {
            Picker("Provider", selection: settings.binding(\.ai.provider)) {
                Text("OpenAI").tag(AIConfig.Provider.openAI)
                Text("OpenAI-compatible").tag(AIConfig.Provider.compatible)
            }

            if isCompatible {
                TextField("Base URL", text: settings.binding(\.ai.compatibleBaseURL), prompt: Text("http://localhost:11434/v1"))
                    .autocorrectionDisabled()
                if let problem = baseURLProblem {
                    Text(problem).font(.caption).foregroundStyle(.red)
                } else {
                    Text("Ollama, LM Studio, OpenRouter, a proxy… Plain http is allowed only for local servers.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                LabeledContent("Base URL") {
                    Text(AIConfig.openAIBaseURL).foregroundStyle(.secondary)
                }
            }

            modelRow
            if !isCompatible, AIConfig.supportsReasoning(model: settings.preferences.ai.model) {
                Picker("Reasoning", selection: settings.binding(\.ai.reasoningEffort)) {
                    ForEach(AIConfig.ReasoningEffort.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Text("How long the model thinks before answering. Higher is slower and costs more. Not every model accepts every level; "
                     + "the server says so if it does not.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if models.isEmpty, catalogState == .idle, !isCompatible {
                Text("Save a valid API key to choose from the available models.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// A picker once the provider has listed its models, a text field until then.
    private var modelRow: some View {
        LabeledContent("Model") {
            HStack(spacing: 8) {
                if catalogState == .loading { ProgressView().controlSize(.small) }

                if models.isEmpty {
                    TextField("Model", text: settings.binding(\.ai.model), prompt: Text("gpt-4o-mini"))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                } else {
                    Picker("Model", selection: settings.binding(\.ai.model)) {
                        ForEach(modelOptions, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    Button {
                        Task { await loadModels(manual: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .help("Reload the model list")
                    .disabled(catalogState == .loading)
                }
            }
        }
    }

    /// The listed models, plus the saved one if the provider doesn't list it, so it never vanishes.
    private var modelOptions: [String] {
        let current = settings.preferences.ai.model
        return models.contains(current) || current.isEmpty ? models : [current] + models
    }

    private var baseURLProblem: String? {
        do {
            try OpenAIWire.validate(baseURL: settings.preferences.ai.compatibleBaseURL)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: API key

    private var keySection: some View {
        Section("API key") {
            SecureField("Key", text: $tokenDraft,
                        prompt: Text(settings.hasToken ? "Saved. Paste a new key to replace it" : "sk-…"))
                .autocorrectionDisabled()

            HStack {
                Button("Save key", action: saveKey)
                    .disabled(tokenDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                if settings.hasToken {
                    Button("Remove key", role: .destructive, action: removeKey)
                }
                Spacer()
                if let keyMessage {
                    Text(keyMessage.text)
                        .font(.caption)
                        .foregroundStyle(keyMessage.isError ? .red : .green)
                }
            }

            Text("Stored in your Keychain, never in the preferences file. Local servers usually don't need a key.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func saveKey() {
        do {
            try settings.saveToken(tokenDraft)
            tokenDraft = ""
            keyMessage = Message(text: "Saved", isError: false)
        } catch {
            keyMessage = Message(text: error.localizedDescription, isError: true)
        }
    }

    private func removeKey() {
        do {
            try settings.clearToken()
            keyMessage = Message(text: "Removed", isError: false)
        } catch {
            keyMessage = Message(text: error.localizedDescription, isError: true)
        }
    }

    // MARK: Connection

    private var connectionSection: some View {
        Section {
            HStack {
                Button("Test connection") { Task { await loadModels(manual: true) } }
                    .disabled(catalogState == .loading)
                Spacer()
                switch catalogState {
                case .loaded:
                    Text("Connected · \(models.count) model\(models.count == 1 ? "" : "s")")
                        .font(.caption).foregroundStyle(.green)
                case .failed(let message):
                    Text(message).font(.caption).foregroundStyle(.red).lineLimit(2)
                case .idle, .loading:
                    EmptyView()
                }
            }
        }
    }

    // MARK: Model list

    /// Whether there is enough configuration to ask the provider for its models.
    private var canFetch: Bool {
        isCompatible ? baseURLProblem == nil : settings.hasToken
    }

    /// `manual` is a click (Test connection, reload): it explains why nothing was fetched and doesn't
    /// wait. Automatic loads are debounced, so typing a URL doesn't send a request per keystroke.
    private func loadModels(manual: Bool) async {
        guard canFetch else {
            models = []
            catalogState = manual ? .failed(missingConfigReason) : .idle
            return
        }

        if !manual {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
        }

        catalogState = .loading
        do {
            models = try await catalog.availableModels()
            catalogState = .loaded
        } catch is CancellationError {
            return // superseded by a newer load
        } catch {
            models = []
            catalogState = .failed(error.localizedDescription)
        }
    }

    private var missingConfigReason: String {
        (isCompatible ? baseURLProblem : AssistantError.missingToken.errorDescription) ?? "Not configured."
    }
}
