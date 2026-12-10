import Foundation
import Observation

enum BoardTransferFormat: Equatable, Sendable {
    case markdown
    case json

    var fileExtension: String { self == .markdown ? "md" : "json" }
}

/// Progress of an export or import, for the toast of the main window.
enum BoardTransferStatus: Equatable, Sendable {
    case idle
    case working
    case done(String)
    case failed(String)
}

extension BoardExportSnapshot {
    /// The board `rootID` and every board below it, with their columns, cards and checklists.
    @MainActor
    init(session: BoardSession, rootID: UUID) {
        let ids = Set([rootID] + session.descendants(of: rootID).map(\.id))
        let columns = session.allColumns.filter { ids.contains($0.boardID) }
        let columnIDs = Set(columns.map(\.id))
        let cards = session.allCards.filter { columnIDs.contains($0.columnID) }
        let cardIDs = Set(cards.map(\.id))
        self.init(rootID: rootID, boards: session.boards.filter { ids.contains($0.id) }, columns: columns, cards: cards,
                  items: session.allChecklistItems.filter { cardIDs.contains($0.cardID) }, timeZone: session.calendar.timeZone)
    }
}

/// Use cases: export a board (and its sub-boards) to a file and import a file as a NEW board. An import never
/// overwrites or merges into existing boards.
@Observable
@MainActor
final class BoardTransferSession {
    private(set) var status: BoardTransferStatus = .idle

    @ObservationIgnored private let board: BoardSession
    @ObservationIgnored private let dialogs: any FileDialogPort

    init(board: BoardSession, dialogs: any FileDialogPort) {
        self.board = board
        self.dialogs = dialogs
    }

    func dismissStatus() { status = .idle }

    // MARK: - Export

    func exportBoard(id: UUID, format: BoardTransferFormat) async {
        guard let root = board.boards.first(where: { $0.id == id }) else {
            status = .failed("That board no longer exists.")
            return
        }
        status = .working
        let snapshot = BoardExportSnapshot(session: board, rootID: id)
        let contents: Data?
        switch format {
        case .markdown: contents = BoardExporter.markdown(snapshot).map { Data($0.utf8) }
        case .json: contents = BoardExporter.json(snapshot)
        }
        guard let contents else {
            status = .failed("The board could not be exported.")
            return
        }
        let saved = await dialogs.askToSave(suggestedName: Self.fileName(root.title), contents: contents, fileExtension: format.fileExtension)
        status = saved ? .done("Exported \"\(root.title)\"") : .idle
    }

    static func fileName(_ title: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let cleaned = title.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        return String((cleaned.isEmpty ? "Board" : cleaned).prefix(100))
    }

    // MARK: - Import

    func importBoard() async {
        guard let file = await dialogs.askToOpen(allowedExtensions: ["md", "markdown", "json", "txt"]) else {
            status = .idle
            return
        }
        status = .working
        let plan: BoardImportPlan
        do {
            plan = try BoardImporter.plan(from: file.data, timeZone: board.calendar.timeZone)
        } catch {
            status = .failed(error.localizedDescription)
            return
        }
        var firstRoot: UUID?
        for root in plan.boards {
            guard let created = await create(root, parent: nil) else {
                status = .failed(board.errorMessage ?? "The board could not be created.")
                return
            }
            firstRoot = firstRoot ?? created
        }
        if let message = board.errorMessage {
            status = .failed("The import could not be saved: \(message)")
            return
        }
        if let firstRoot { board.selectBoard(id: firstRoot) }
        let name = plan.boards.first?.title ?? file.name
        status = .done("Imported \"\(name)\" (\(plan.boardCount) boards, \(plan.cardCount) cards)")
    }

    /// Creates the board, its columns and cards, then its sub-boards. Returns the new board's id.
    private func create(_ node: BoardNode, parent: UUID?) async -> UUID? {
        let known = Set(board.boards.map(\.id))
        await board.addBoard(title: node.title, parent: parent)
        guard let created = board.boards.first(where: { !known.contains($0.id) })?.id else { return nil }
        if let hex = node.colorHex { await board.setBoardColor(id: created, hex: hex) }
        await fill(node.columns, in: created)
        for child in node.children {
            guard await create(child, parent: created) != nil else { return nil }
        }
        return created
    }

    private func fill(_ columns: [BoardColumnNode], in boardID: UUID) async {
        guard !columns.isEmpty else { return }
        let defaults = board.allColumns.filter { $0.boardID == boardID }.map(\.id)
        board.selectBoard(id: boardID)
        for node in columns {
            await board.addColumn(title: node.title)
            guard let column = board.columns.last else { continue }
            if node.isDone { await board.setColumnIsDone(id: column.id, true) }
            if let hex = node.colorHex { await board.setColumnColor(id: column.id, hex: hex) }
            if let limit = node.wipLimit { await board.setWIPLimit(id: column.id, limit) }
            for card in node.cards { await add(card, to: column.id) }
        }
        for id in defaults { await board.deleteColumn(id: id, moveCardsTo: nil) }
    }

    private func add(_ node: BoardCardNode, to columnID: UUID) async {
        await board.addCard(title: node.title, to: columnID)
        guard var card = board.cards(in: columnID).last else { return }
        card.notes = node.notes
        card.priority = node.priority
        card.dueDate = node.dueDate
        card.labels = node.labels
        await board.updateCard(card)
        for item in node.checklist {
            await board.addChecklistItem(text: item.text, to: card.id)
            guard item.isDone, let last = board.checklist(for: card.id).last else { continue }
            await board.toggleChecklistItem(id: last.id)
        }
    }
}
