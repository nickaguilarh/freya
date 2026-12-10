import XCTest

final class BoardExportImportTests: XCTestCase {
    private let zone = TimeZone(identifier: "UTC") ?? .current

    private var due: Date { Date(timeIntervalSince1970: 1_798_675_200) } // 2026-12-31T00:00:00Z

    private func sample() -> BoardNode {
        BoardNode(title: "IDBi", colorHex: "#FF9F0A", columns: [
            BoardColumnNode(title: "To Do", colorHex: "#0A84FF", wipLimit: 3, cards: [
                BoardCardNode(title: "Ship it", notes: "line one\nline two\n\n  indented", priority: 2, dueDate: due, labels: ["api", "urgent"],
                              checklist: [BoardChecklistNode(text: "design", isDone: true), BoardChecklistNode(text: "build")]),
                BoardCardNode(title: "Plain")
            ]),
            BoardColumnNode(title: "Done", isDone: true, cards: [BoardCardNode(title: "Old", notes: "single line")])
        ], children: [
            BoardNode(title: "id-backend", columns: [BoardColumnNode(title: "Backlog", cards: [BoardCardNode(title: "Auth")])], children: [
                BoardNode(title: "api", columns: [BoardColumnNode(title: "Todo")])
            ])
        ])
    }

    func testMarkdownShape() {
        let text = BoardExporter.markdown(sample(), timeZone: zone)
        XCTAssertTrue(text.hasPrefix("# IDBi\ncolor: #FF9F0A\n\n## To Do\ncolor: #0A84FF\nwip: 3\n- [ ] Ship it\n  priority: 2\n  due: 2026-12-31\n"))
        XCTAssertTrue(text.contains("## Done ✓\n"))
        XCTAssertTrue(text.contains("  labels: api, urgent\n"))
        XCTAssertTrue(text.contains("  notes:\n    line one\n    line two\n    \n      indented\n"))
        XCTAssertTrue(text.contains("  - [x] design\n  - [ ] build\n"))
        XCTAssertTrue(text.contains("\n### id-backend\n\n#### Backlog\n- [ ] Auth\n"))
        XCTAssertTrue(text.contains("\n##### api\n\n###### Todo\n"))
    }

    func testMarkdownRoundTrip() throws {
        let text = BoardExporter.markdown(sample(), timeZone: zone)
        let plan = try BoardImporter.plan(from: Data(text.utf8), timeZone: zone)
        XCTAssertEqual(plan.boards, [sample().withoutIDs])
        XCTAssertEqual(plan.boardCount, 3)
        XCTAssertEqual(plan.columnCount, 4)
        XCTAssertEqual(plan.cardCount, 4)
        XCTAssertEqual(plan.checklistCount, 2)
    }

    func testJSONRoundTripAndStability() throws {
        let data = try XCTUnwrap(BoardExporter.json(sample()))
        XCTAssertEqual(data, BoardExporter.json(sample()))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["format"] as? String, "freya-board")
        XCTAssertEqual(object["version"] as? Int, 1)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("2026-12-31T00:00:00Z"))
        let plan = try BoardImporter.plan(from: data, timeZone: zone)
        XCTAssertEqual(plan.boards, [sample().withoutIDs])
    }

    func testJSONKeepsIDsAndImportDropsThem() throws {
        let id = UUID()
        var root = sample()
        root.id = id
        let data = try XCTUnwrap(BoardExporter.json(root))
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains(id.uuidString))
        XCTAssertNil(try BoardImporter.plan(from: data).boards.first?.id)
    }

    func testJSONFromSnapshot() throws {
        let board = Board(id: UUID(), title: "B", colorHex: nil, position: 0, createdAt: Date(), updatedAt: Date())
        let column = BoardColumn(id: UUID(), boardID: board.id, title: "C", colorHex: nil, position: 0, isDone: true, wipLimit: nil,
                                 createdAt: Date(), updatedAt: Date())
        let card = BoardCard(id: UUID(), columnID: column.id, title: "K", notes: "", priority: 1, dueDate: nil, labels: [], position: 0,
                             createdAt: Date(), updatedAt: Date())
        let item = ChecklistItem(id: UUID(), cardID: card.id, text: "i", isDone: true, position: 0, createdAt: Date(), updatedAt: Date())
        let snapshot = BoardExportSnapshot(rootID: board.id, boards: [board], columns: [column], cards: [card], items: [item], timeZone: zone)
        let tree = try XCTUnwrap(BoardExporter.tree(from: snapshot))
        XCTAssertEqual(tree.columns.first?.cards.first?.checklist.first?.id, item.id)
        XCTAssertNil(BoardExporter.tree(from: BoardExportSnapshot(rootID: UUID(), boards: [], columns: [], cards: [], items: [])))
    }

    func testTolerantMarkdown() throws {
        let text = """
        intro text that is ignored
        - [ ] Orphan card

        ## Column A
        random line
        * [x] Star card
          priority: 99
          labels:  a , ,b, a
          due: not-a-date
          - first
          - [X] second
          unknown: value
        - [ ]
        -    Spaced title
        ## ✓
        """
        let plan = try BoardImporter.plan(from: Data(text.utf8), timeZone: zone)
        let board = try XCTUnwrap(plan.boards.first)
        XCTAssertEqual(plan.boards.count, 1)
        XCTAssertEqual(board.title, "Imported board")
        XCTAssertEqual(board.columns.map(\.title), ["Imported", "Column A"])
        let cards = board.columns.flatMap(\.cards)
        XCTAssertEqual(cards.map(\.title), ["Orphan card", "Star card", "Spaced title"])
        let star = cards[1]
        XCTAssertEqual(star.priority, 3)
        XCTAssertEqual(star.labels, ["a", "b"])
        XCTAssertNil(star.dueDate)
        XCTAssertEqual(star.checklist, [BoardChecklistNode(text: "first"), BoardChecklistNode(text: "second", isDone: true)])
    }

    func testNegativePriorityAndBlankTitlesAreDropped() throws {
        let json = """
        {"format":"freya-board","version":1,"boards":[
          {"title":"  ","columns":[]},
          {"title":"Ok","color":"red","columns":[{"title":"","cards":[]},{"title":"C","wip_limit":-4,"cards":[
            {"title":"x","priority":-5},{"title":"  "},{"title":42},{"title":"y","due_date":"2026-12-31","checklist":[{"text":""},{"text":"z"}]}]}]}]}
        """
        let plan = try BoardImporter.plan(from: Data(json.utf8), timeZone: zone)
        let board = try XCTUnwrap(plan.boards.first)
        XCTAssertEqual(plan.boards.count, 1)
        XCTAssertNil(board.colorHex)
        XCTAssertEqual(board.columns.count, 1)
        XCTAssertNil(board.columns[0].wipLimit)
        XCTAssertEqual(board.columns[0].cards.map(\.title), ["x", "y"])
        XCTAssertEqual(board.columns[0].cards[0].priority, 0)
        XCTAssertEqual(board.columns[0].cards[1].dueDate, due)
        XCTAssertEqual(board.columns[0].cards[1].checklist.map(\.text), ["z"])
    }

    func testHostileInputIsRejectedOrCapped() throws {
        XCTAssertThrowsError(try BoardImporter.plan(from: Data())) { XCTAssertEqual($0 as? BoardImportError, .empty) }
        XCTAssertThrowsError(try BoardImporter.plan(from: Data("{not json".utf8))) { XCTAssertEqual($0 as? BoardImportError, .empty) }
        XCTAssertThrowsError(try BoardImporter.plan(from: Data(#"{"format":"other","boards":[]}"#.utf8)))
        XCTAssertThrowsError(try BoardImporter.plan(from: Data(#"{"format":"freya-board","version":2,"boards":[{"title":"x"}]}"#.utf8))) {
            XCTAssertEqual($0 as? BoardImportError, .unsupportedVersion(2))
        }
        XCTAssertThrowsError(try BoardImporter.plan(from: Data(repeating: 97, count: BoardImporter.maxBytes + 1))) {
            XCTAssertEqual($0 as? BoardImportError, .tooLarge)
        }
        let binary = Data((0..<2_000).map { UInt8($0 % 256) })
        _ = try? BoardImporter.plan(from: binary)
    }

    func testCountAndLengthCaps() throws {
        var text = "# " + String(repeating: "T", count: 1_000) + "\n## Col\n"
        for index in 0..<(BoardImporter.maxCards + 50) {
            text += "- [ ] Card \(index)\n  notes: " + String(repeating: "n", count: index == 0 ? 20_000 : 1) + "\n"
            if index < 3 { for item in 0..<150 { text += "  - [ ] item \(item)\n" } }
        }
        for index in 0..<80 { text += "# Extra \(index)\n" }
        let plan = try BoardImporter.plan(from: Data(text.utf8))
        XCTAssertEqual(plan.boardCount, BoardImporter.maxBoards)
        XCTAssertEqual(plan.cardCount, BoardImporter.maxCards)
        let first = try XCTUnwrap(plan.boards.first)
        XCTAssertEqual(first.title.count, BoardImporter.maxTitle)
        let card = try XCTUnwrap(first.columns.first?.cards.first)
        XCTAssertEqual(card.notes.count, BoardImporter.maxNotes)
        XCTAssertEqual(card.checklist.count, BoardImporter.maxChecklistItemsPerCard)
    }

    func testDeepJSONBoardsAreCappedAtThreeLevels() throws {
        let json = #"{"format":"freya-board","version":1,"boards":[{"title":"1","boards":[{"title":"2","boards":[{"title":"3","boards":[{"title":"4"}]}]}]}]}"#
        let plan = try BoardImporter.plan(from: Data(json.utf8))
        XCTAssertEqual(plan.boardCount, 3)
        XCTAssertEqual(plan.boards[0].children[0].children[0].children, [])
    }
}

@MainActor
final class BoardTransferSessionTests: XCTestCase {
    private func makeSession() async -> (BoardSession, BoardTransferSession, InMemoryFileDialogs) {
        let board = BoardSession(store: InMemoryBoardStore())
        await board.load()
        let dialogs = InMemoryFileDialogs()
        return (board, BoardTransferSession(board: board, dialogs: dialogs), dialogs)
    }

    private func populate(_ board: BoardSession) async throws -> UUID {
        await board.addBoard(title: "Work")
        let root = try XCTUnwrap(board.selectedBoardID)
        await board.addBoard(title: "Backend", parent: root)
        board.selectBoard(id: root)
        let todo = try XCTUnwrap(board.columns.first)
        await board.addCard(title: "Plan", to: todo.id)
        var card = try XCTUnwrap(board.cards(in: todo.id).first)
        card.notes = "hello"
        card.priority = 2
        card.labels = ["x"]
        await board.updateCard(card)
        await board.addChecklistItem(text: "step", to: card.id)
        await board.toggleChecklistItem(id: try XCTUnwrap(board.checklist(for: card.id).first).id)
        return root
    }

    func testExportMarkdownAndJSON() async throws {
        let (board, transfer, dialogs) = await makeSession()
        let root = try await populate(board)
        await transfer.exportBoard(id: root, format: .markdown)
        let file = try XCTUnwrap(dialogs.saved.last)
        XCTAssertEqual(file.suggestedName, "Work")
        XCTAssertEqual(file.fileExtension, "md")
        let text = String(decoding: file.contents, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("# Work\n"))
        XCTAssertTrue(text.contains("- [ ] Plan\n  priority: 2\n  labels: x\n  notes: hello\n  - [x] step\n"))
        XCTAssertTrue(text.contains("### Backend\n"))
        XCTAssertEqual(transfer.status, .done("Exported \"Work\""))

        await transfer.exportBoard(id: root, format: .json)
        XCTAssertEqual(dialogs.saved.last?.fileExtension, "json")
        let plan = try BoardImporter.plan(from: try XCTUnwrap(dialogs.saved.last?.contents))
        XCTAssertEqual(plan.boardCount, 2)
    }

    func testExportCancelAndMissingBoard() async throws {
        let (board, transfer, dialogs) = await makeSession()
        dialogs.cancelsSave = true
        await transfer.exportBoard(id: try XCTUnwrap(board.selectedBoardID), format: .json)
        XCTAssertEqual(transfer.status, .idle)
        XCTAssertTrue(dialogs.saved.isEmpty)
        await transfer.exportBoard(id: UUID(), format: .json)
        guard case .failed = transfer.status else { return XCTFail("expected failure") }
    }

    func testImportCreatesNewBoardAndTouchesNothingElse() async throws {
        let (board, transfer, dialogs) = await makeSession()
        let root = try await populate(board)
        await transfer.exportBoard(id: root, format: .markdown)
        let exported = try XCTUnwrap(dialogs.saved.last)

        let boardsBefore = board.boards
        let columnsBefore = board.allColumns
        let cardsBefore = board.allCards
        let itemsBefore = board.allChecklistItems

        dialogs.fileToOpen = ("work.md", exported.contents)
        await transfer.importBoard()

        XCTAssertEqual(dialogs.openRequests.last?.contains("json"), true)
        guard case .done = transfer.status else { return XCTFail("expected done, got \(transfer.status)") }
        XCTAssertEqual(board.boards.count, boardsBefore.count + 2)
        for old in boardsBefore { XCTAssertTrue(board.boards.contains(old)) }
        for old in columnsBefore { XCTAssertTrue(board.allColumns.contains(old)) }
        for old in cardsBefore { XCTAssertTrue(board.allCards.contains(old)) }
        for old in itemsBefore { XCTAssertTrue(board.allChecklistItems.contains(old)) }

        let created = try XCTUnwrap(board.selectedBoard)
        XCTAssertNotEqual(created.id, root)
        XCTAssertEqual(created.title, "Work")
        XCTAssertNil(created.parentID)
        let subs = board.children(of: created.id)
        XCTAssertEqual(subs.map(\.title), ["Backend"])
        let columns = board.columns
        XCTAssertEqual(columns.count, 3)
        let card = try XCTUnwrap(board.cards(in: try XCTUnwrap(columns.first).id).first)
        XCTAssertEqual(card.title, "Plan")
        XCTAssertEqual(card.notes, "hello")
        XCTAssertEqual(card.priority, 2)
        XCTAssertEqual(card.labels, ["x"])
        let items = board.checklist(for: card.id)
        XCTAssertEqual(items.map(\.text), ["step"])
        XCTAssertEqual(items.map(\.isDone), [true])
        XCTAssertEqual(columns.map(\.isDone), board.columns.map(\.isDone))
    }

    func testImportReplacesDefaultColumnsWithTheFilesColumns() async throws {
        let (board, transfer, dialogs) = await makeSession()
        let md = "# Roadmap\n\n## Ideas\n- [ ] A\n\n## Shipped ✓\n- [ ] B\n"
        dialogs.fileToOpen = ("r.md", Data(md.utf8))
        await transfer.importBoard()
        XCTAssertEqual(board.selectedBoard?.title, "Roadmap")
        XCTAssertEqual(board.columns.map(\.title), ["Ideas", "Shipped"])
        XCTAssertEqual(board.columns.map(\.isDone), [false, true])
        XCTAssertEqual(board.cards.count, 2)
    }

    func testImportFailuresChangeNothing() async throws {
        let (board, transfer, dialogs) = await makeSession()
        let before = board.boards
        await transfer.importBoard()
        XCTAssertEqual(transfer.status, .idle)
        dialogs.fileToOpen = ("big.md", Data(repeating: 97, count: BoardImporter.maxBytes + 1))
        await transfer.importBoard()
        guard case .failed = transfer.status else { return XCTFail("expected failure") }
        dialogs.fileToOpen = ("empty.json", Data("{}".utf8))
        await transfer.importBoard()
        guard case .failed = transfer.status else { return XCTFail("expected failure") }
        XCTAssertEqual(board.boards, before)
    }

    func testFileNameIsSanitized() {
        XCTAssertEqual(BoardTransferSession.fileName("a/b:c"), "a-b-c")
        XCTAssertEqual(BoardTransferSession.fileName("  "), "Board")
    }

    func testToolboxExportMarkdown() async throws {
        let (board, _, _) = await makeSession()
        let root = try await populate(board)
        let toolbox = BoardToolbox(board: board)
        let result = await toolbox.call(name: "board_export_markdown", argumentsJSON: "{\"board_id\":\"\(root.uuidString)\"}")
        XCTAssertFalse(result.isError)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any])
        XCTAssertTrue((object["markdown"] as? String)?.contains("- [ ] Plan") == true)
        let spec = try XCTUnwrap(toolbox.tools.first { $0.name == "board_export_markdown" })
        XCTAssertTrue(spec.readOnly)
    }
}
