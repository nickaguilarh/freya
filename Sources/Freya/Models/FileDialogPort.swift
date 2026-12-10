import Foundation

/// Port: asks the user for a file to write or read. Implemented with the system panels in `Window/FileDialogs`.
@MainActor
protocol FileDialogPort: AnyObject {
    /// Shows a save panel. Returns true once `contents` is written, false when the user cancels or the write fails.
    func askToSave(suggestedName: String, contents: Data, fileExtension: String) async -> Bool
    /// Shows an open panel. Returns the file's name and bytes, or nil when the user cancels or the file cannot be read.
    func askToOpen(allowedExtensions: [String]) async -> (name: String, data: Data)?
}

/// In-memory dialogs for tests and `--debug-*` runs: nothing touches the disk.
@MainActor
final class InMemoryFileDialogs: FileDialogPort {
    struct SavedFile: Equatable {
        var suggestedName: String
        var fileExtension: String
        var contents: Data
    }

    private(set) var saved: [SavedFile] = []
    private(set) var openRequests: [[String]] = []
    /// What the next open returns; nil simulates a cancel.
    var fileToOpen: (name: String, data: Data)?
    /// Simulates the user cancelling the next save.
    var cancelsSave = false

    init() {}

    func askToSave(suggestedName: String, contents: Data, fileExtension: String) async -> Bool {
        guard !cancelsSave else { return false }
        saved.append(SavedFile(suggestedName: suggestedName, fileExtension: fileExtension, contents: contents))
        return true
    }

    func askToOpen(allowedExtensions: [String]) async -> (name: String, data: Data)? {
        openRequests.append(allowedExtensions)
        return fileToOpen
    }
}
