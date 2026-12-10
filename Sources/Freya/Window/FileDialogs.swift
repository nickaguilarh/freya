import AppKit
import UniformTypeIdentifiers

/// `FileDialogPort` over `NSSavePanel` and `NSOpenPanel`.
@MainActor
final class FileDialogs: FileDialogPort {
    /// Larger files are refused before reading them (the importer has its own, smaller limit).
    static let maxOpenBytes = 16 * 1_048_576

    func askToSave(suggestedName: String, contents: Data, fileExtension: String) async -> Bool {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName + "." + fileExtension
        if let type = UTType(filenameExtension: fileExtension) { panel.allowedContentTypes = [type] }
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        do {
            try contents.write(to: url, options: .atomic)
            return true
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
    }

    func askToOpen(allowedExtensions: [String]) async -> (name: String, data: Data)? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = allowedExtensions.compactMap { UTType(filenameExtension: $0) }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= Self.maxOpenBytes else {
                let alert = NSAlert()
                alert.messageText = "The file is too large to import."
                alert.runModal()
                return nil
            }
            return (url.lastPathComponent, try Data(contentsOf: url))
        } catch {
            NSAlert(error: error).runModal()
            return nil
        }
    }
}
