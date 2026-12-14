import Foundation

/// Where the local voice model stands.
enum VoiceModelState: Equatable {
    case notDownloaded
    /// `progress` is the fraction fetched (0...1); nil while the files are being prepared, which has no figure.
    case downloading(progress: Double?)
    case ready
    case failed(String)
}

extension VoiceModelState {
    var isDownloading: Bool {
        if case .downloading = self { return true }
        return false
    }
}

/// Port: the state of the local voice model and a way to fetch it. The Kokoro adapter lives outside Models.
@MainActor
protocol VoiceModelStatus: AnyObject {
    var state: VoiceModelState { get }
    /// Downloads and prepares the model. Does nothing while it is already downloading or ready.
    func download()
}

/// In-memory fake for tests and `--debug-*` runs: `download()` only moves the state along.
@MainActor
final class InMemoryVoiceModel: VoiceModelStatus {
    private(set) var state: VoiceModelState
    private(set) var downloads = 0

    init(state: VoiceModelState = .notDownloaded) { self.state = state }

    func download() {
        guard !state.isDownloading, state != .ready else { return }
        downloads += 1
        state = .downloading(progress: 0)
    }

    func finish(_ result: VoiceModelState) { state = result }
}

/// Kokoro voices Freya offers, and the rule for the "Automatic" choice.
enum KokoroVoices {
    static let spanish = "ef_dora"
    static let englishDefault = "af_heart"
    static let all: [(id: String, name: String)] = [
        (spanish, "Dora (ES)"), (englishDefault, "Heart (EN)"), ("af_bella", "Bella (EN)"),
    ]

    /// The voice to use: the chosen one, or (empty) `ef_dora` for Spanish (`es`, `es-MX`...) and `af_heart` otherwise.
    static func resolve(chosen: String, language: String?) -> String {
        let chosen = chosen.trimmingCharacters(in: .whitespaces)
        if !chosen.isEmpty { return chosen }
        return language?.lowercased().hasPrefix("es") == true ? spanish : englishDefault
    }

    /// Kokoro ids start with the language letter (`e` = Spanish); everything else Freya offers is English.
    static func isSpanish(_ voice: String) -> Bool { voice.hasPrefix("e") }
}
