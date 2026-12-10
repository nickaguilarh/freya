import XCTest

@MainActor
final class BoardToolboxTests: XCTestCase {
    private func makeToolbox() async -> (BoardToolbox, BoardSession) {
        let session = BoardSession(store: InMemoryBoardStore())
        await session.load()
        return (BoardToolbox(board: session), session)
    }

    private func json(_ result: AIToolResult) throws -> [String: Any] {
        let data = Data(result.text.utf8)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func run(_ toolbox: BoardToolbox, _ name: String, _ args: String = "{}") async -> AIToolResult {
        await toolbox.call(name: name, argumentsJSON: args)
    }

    func testProviderIdentityAndNames() async {
        let (toolbox, _) = await makeToolbox()
        XCTAssertEqual(toolbox.id, "board")
        XCTAssertEqual(toolbox.title, "Board")
        XCTAssertEqual(toolbox.tools.count, 18)
        XCTAssertTrue(toolbox.tools.allSatisfy { $0.name.hasPrefix("board_") })
        let readOnly = Set(toolbox.tools.filter(\.readOnly).map(\.name))
        XCTAssertEqual(readOnly, ["board_list_boards", "board_get_board", "board_search_cards", "board_export_markdown"])
        for tool in toolbox.tools {
            let data = Data(tool.inputSchemaJSON.utf8)
            XCTAssertNotNil(try? JSONSerialization.jsonObject(with: data), tool.name)
        }
    }

    func testListBoards() async throws {
        let (toolbox, _) = await makeToolbox()
        let result = await run(toolbox, "board_list_boards")
        XCTAssertFalse(result.isError)
        let boards = try XCTUnwrap(json(result)["boards"] as? [[String: Any]])
        XCTAssertEqual(boards.count, 1)
        XCTAssertEqual(boards.first?["title"] as? String, "Personal")
    }

    func testCreateCardWithFieldsAndGetBoard() async throws {
        let (toolbox, session) = await makeToolbox()
        let column = try XCTUnwrap(session.columns.first)
        let args = """
        {"column_id": "\(column.id.uuidString)", "title": "  Pay rent ", "notes": "n", "priority": 2,
         "due_date": "2026-12-31", "labels": ["home", "Home", " money "]}
        """
        let result = await run(toolbox, "board_create_card", args)
        XCTAssertFalse(result.isError, result.text)
        let card = try XCTUnwrap(json(result)["created"] as? [String: Any])
        XCTAssertEqual(card["title"] as? String, "Pay rent")
        XCTAssertEqual(card["priority"] as? Int, 2)
        XCTAssertEqual(card["due_date"] as? String, "2026-12-31")
        XCTAssertEqual(card["labels"] as? [String], ["home", "money"])
        XCTAssertEqual(session.cards.count, 1)

        let board = try json(await run(toolbox, "board_get_board"))
        let columns = try XCTUnwrap(board["columns"] as? [[String: Any]])
        XCTAssertEqual(columns.count, 3)
        XCTAssertEqual((columns[0]["cards"] as? [[String: Any]])?.count, 1)
    }

    func testMoveAndUpdateAndDelete() async throws {
        let (toolbox, session) = await makeToolbox()
        let first = try XCTUnwrap(session.columns.first)
        let last = try XCTUnwrap(session.columns.last)
        let created = try json(await run(toolbox, "board_create_card",
                                         #"{"column_id": "\#(first.id.uuidString)", "title": "A"}"#))
        let id = try XCTUnwrap((created["created"] as? [String: Any])?["id"] as? String)

        let moved = await run(toolbox, "board_move_card", #"{"card_id": "\#(id)", "column_id": "\#(last.id.uuidString)"}"#)
        XCTAssertFalse(moved.isError, moved.text)
        XCTAssertEqual(session.cards.first?.columnID, last.id)

        let updated = await run(toolbox, "board_update_card", #"{"card_id": "\#(id)", "title": "B", "priority": 3}"#)
        XCTAssertFalse(updated.isError, updated.text)
        XCTAssertEqual(session.cards.first?.title, "B")
        XCTAssertEqual(session.cards.first?.priority, 3)

        let cleared = await run(toolbox, "board_update_card", #"{"card_id": "\#(id)", "due_date": null}"#)
        XCTAssertFalse(cleared.isError, cleared.text)

        let found = try json(await run(toolbox, "board_search_cards", #"{"query": "b"}"#))
        XCTAssertEqual(found["total"] as? Int, 1)

        let deleted = await run(toolbox, "board_delete_card", #"{"card_id": "\#(id)"}"#)
        XCTAssertFalse(deleted.isError, deleted.text)
        XCTAssertTrue(deleted.text.contains("\"B\""))
        XCTAssertTrue(session.cards.isEmpty)
    }

    func testColumnsAndBoards() async throws {
        let (toolbox, session) = await makeToolbox()
        let created = await run(toolbox, "board_create_column", #"{"title": "Review"}"#)
        XCTAssertFalse(created.isError, created.text)
        XCTAssertEqual(session.columns.count, 4)
        let columnID = try XCTUnwrap(session.columns.last?.id)

        let renamed = await run(toolbox, "board_rename_column", #"{"column_id": "\#(columnID.uuidString)", "title": "QA"}"#)
        XCTAssertFalse(renamed.isError, renamed.text)
        XCTAssertEqual(session.columns.last?.title, "QA")

        let removed = await run(toolbox, "board_delete_column", #"{"column_id": "\#(columnID.uuidString)"}"#)
        XCTAssertFalse(removed.isError, removed.text)
        XCTAssertEqual(session.columns.count, 3)

        let board = await run(toolbox, "board_create_board", #"{"title": "Work"}"#)
        XCTAssertFalse(board.isError, board.text)
        XCTAssertEqual(session.boards.count, 2)
        let boardID = try XCTUnwrap(session.boards.last?.id)
        let renamedBoard = await run(toolbox, "board_rename_board", #"{"board_id": "\#(boardID.uuidString)", "title": "Job"}"#)
        XCTAssertFalse(renamedBoard.isError, renamedBoard.text)
        let deleted = await run(toolbox, "board_delete_board", #"{"board_id": "\#(boardID.uuidString)"}"#)
        XCTAssertFalse(deleted.isError, deleted.text)
        XCTAssertEqual(session.boards.count, 1)

        let onlyID = try XCTUnwrap(session.boards.first?.id)
        let refused = await run(toolbox, "board_delete_board", #"{"board_id": "\#(onlyID.uuidString)"}"#)
        XCTAssertTrue(refused.isError)
    }

    func testBadArguments() async throws {
        let (toolbox, session) = await makeToolbox()
        let column = try XCTUnwrap(session.columns.first)
        let cases: [(String, String)] = [
            ("board_create_card", "not json"),
            ("board_create_card", "[1,2]"),
            ("board_create_card", "{}"),
            ("board_create_card", #"{"column_id": "nope", "title": "x"}"#),
            ("board_create_card", #"{"column_id": "\#(UUID().uuidString)", "title": "x"}"#),
            ("board_create_card", #"{"column_id": "\#(column.id.uuidString)", "title": "   "}"#),
            ("board_create_card", #"{"column_id": "\#(column.id.uuidString)", "title": "x", "priority": 9}"#),
            ("board_create_card", #"{"column_id": "\#(column.id.uuidString)", "title": "x", "priority": true}"#),
            ("board_create_card", #"{"column_id": "\#(column.id.uuidString)", "title": "x", "due_date": "tomorrow"}"#),
            ("board_create_card", #"{"column_id": "\#(column.id.uuidString)", "title": "x", "labels": [1]}"#),
            ("board_update_card", #"{"card_id": "\#(UUID().uuidString)", "title": "x"}"#),
            ("board_move_card", #"{"card_id": "\#(UUID().uuidString)", "column_id": "\#(column.id.uuidString)"}"#),
            ("board_delete_card", #"{"card_id": 5}"#),
            ("board_get_board", #"{"board_id": "\#(UUID().uuidString)"}"#)
        ]
        for (name, args) in cases {
            let result = await run(toolbox, name, args)
            XCTAssertTrue(result.isError, "\(name) \(args)")
            XCTAssertFalse(result.text.isEmpty)
        }
        XCTAssertTrue(session.cards.isEmpty)
    }

    func testUnknownTool() async {
        let (toolbox, _) = await makeToolbox()
        let result = await run(toolbox, "board_explode")
        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.text.contains("board_list_boards"))
        let unprefixed = await run(toolbox, "list_boards")
        XCTAssertTrue(unprefixed.isError)
    }

    func testSearchIsCappedAndSaysSo() async throws {
        let (toolbox, session) = await makeToolbox()
        let column = try XCTUnwrap(session.columns.first)
        for index in 0..<(BoardToolbox.searchLimit + 5) {
            await session.addCard(title: "task \(index)", to: column.id)
        }
        let result = try json(await run(toolbox, "board_search_cards", #"{"query": "task"}"#))
        XCTAssertEqual(result["total"] as? Int, BoardToolbox.searchLimit + 5)
        XCTAssertEqual((result["cards"] as? [Any])?.count, BoardToolbox.searchLimit)
        XCTAssertNotNil(result["note"])
    }

    // MARK: - Sub-boards

    private func createBoard(_ toolbox: BoardToolbox, _ title: String, parent: String? = nil) async throws -> [String: Any] {
        let extra = parent.map { ", \"parent_id\": \"\($0)\"" } ?? ""
        let result = await run(toolbox, "board_create_board", "{\"title\": \"\(title)\"\(extra)}")
        XCTAssertFalse(result.isError, result.text)
        return try XCTUnwrap(json(result)["created"] as? [String: Any])
    }

    func testCreateSubBoardAndListShowsParentAndPath() async throws {
        let (toolbox, session) = await makeToolbox()
        let root = try await createBoard(toolbox, "IDBi")
        let rootID = try XCTUnwrap(root["id"] as? String)
        XCTAssertTrue(root["parent_id"] is NSNull)
        let child = try await createBoard(toolbox, "id-backend", parent: rootID)
        XCTAssertEqual(child["parent_id"] as? String, rootID)
        XCTAssertEqual(child["path"] as? String, "IDBi › id-backend")
        XCTAssertEqual((child["columns"] as? [[String: Any]])?.count, 3)

        let listResult = await run(toolbox, "board_list_boards")
        let listed = try XCTUnwrap(json(listResult)["boards"] as? [[String: Any]])
        let entry = try XCTUnwrap(listed.first { $0["title"] as? String == "id-backend" })
        XCTAssertEqual(entry["parent_id"] as? String, rootID)
        XCTAssertEqual(entry["path"] as? String, "IDBi › id-backend")
        XCTAssertEqual(entry["depth"] as? Int, 2)
        let top = try XCTUnwrap(listed.first { $0["title"] as? String == "Personal" })
        XCTAssertTrue(top["parent_id"] is NSNull)
        XCTAssertEqual(session.boards.count, 3)
    }

    func testCreateSubBoardRejectsUnknownParentAndTooDeep() async throws {
        let (toolbox, _) = await makeToolbox()
        let unknown = await run(toolbox, "board_create_board", "{\"title\": \"x\", \"parent_id\": \"\(UUID().uuidString)\"}")
        XCTAssertTrue(unknown.isError)
        let a = try await createBoard(toolbox, "A")
        let b = try await createBoard(toolbox, "B", parent: try XCTUnwrap(a["id"] as? String))
        let c = try await createBoard(toolbox, "C", parent: try XCTUnwrap(b["id"] as? String))
        let tooDeep = await run(toolbox, "board_create_board", "{\"title\": \"D\", \"parent_id\": \"\(try XCTUnwrap(c["id"] as? String))\"}")
        XCTAssertTrue(tooDeep.isError)
        XCTAssertTrue(tooDeep.text.contains("deepest"))
    }

    func testSetParentMovesAndClears() async throws {
        let (toolbox, session) = await makeToolbox()
        let root = try await createBoard(toolbox, "IDBi")
        let rootID = try XCTUnwrap(root["id"] as? String)
        let other = try await createBoard(toolbox, "id-pass")
        let otherID = try XCTUnwrap(other["id"] as? String)

        let moved = await run(toolbox, "board_set_parent", "{\"board_id\": \"\(otherID)\", \"parent_id\": \"\(rootID)\"}")
        XCTAssertFalse(moved.isError, moved.text)
        let entry = try XCTUnwrap(json(moved)["moved"] as? [String: Any])
        XCTAssertEqual(entry["path"] as? String, "IDBi › id-pass")
        XCTAssertEqual(session.depth(of: try XCTUnwrap(UUID(uuidString: otherID))), 2)

        let cleared = await run(toolbox, "board_set_parent", "{\"board_id\": \"\(otherID)\", \"parent_id\": null}")
        XCTAssertFalse(cleared.isError, cleared.text)
        XCTAssertNil(session.boards.first { $0.title == "id-pass" }?.parentID)
    }

    func testSetParentRejectsCyclesSelfAndDepth() async throws {
        let (toolbox, _) = await makeToolbox()
        let a = try await createBoard(toolbox, "A")
        let aID = try XCTUnwrap(a["id"] as? String)
        let b = try await createBoard(toolbox, "B", parent: aID)
        let bID = try XCTUnwrap(b["id"] as? String)
        let c = try await createBoard(toolbox, "C", parent: bID)
        let cID = try XCTUnwrap(c["id"] as? String)
        let d = try await createBoard(toolbox, "D")
        let dID = try XCTUnwrap(d["id"] as? String)

        for (board, parent) in [(aID, aID), (aID, bID), (aID, cID)] {
            let result = await run(toolbox, "board_set_parent", "{\"board_id\": \"\(board)\", \"parent_id\": \"\(parent)\"}")
            XCTAssertTrue(result.isError)
        }
        // D under C would be level 4.
        let deep = await run(toolbox, "board_set_parent", "{\"board_id\": \"\(dID)\", \"parent_id\": \"\(cID)\"}")
        XCTAssertTrue(deep.isError)
        XCTAssertTrue(deep.text.contains("deeper"))
        // A (with two levels below) under D would also be level 4.
        let subtree = await run(toolbox, "board_set_parent", "{\"board_id\": \"\(aID)\", \"parent_id\": \"\(dID)\"}")
        XCTAssertTrue(subtree.isError)
        let unknown = await run(toolbox, "board_set_parent", "{\"board_id\": \"\(dID)\", \"parent_id\": \"\(UUID().uuidString)\"}")
        XCTAssertTrue(unknown.isError)
    }

    func testDeleteBoardReportsSubBoards() async throws {
        let (toolbox, session) = await makeToolbox()
        let a = try await createBoard(toolbox, "A")
        let aID = try XCTUnwrap(a["id"] as? String)
        _ = try await createBoard(toolbox, "B", parent: aID)
        let result = await run(toolbox, "board_delete_board", "{\"board_id\": \"\(aID)\"}")
        XCTAssertFalse(result.isError, result.text)
        let out = try json(result)
        XCTAssertEqual(out["boards_deleted"] as? Int, 2)
        XCTAssertEqual(out["columns_deleted"] as? Int, 6)
        XCTAssertEqual(session.boards.map(\.title), ["Personal"])
    }
}

@MainActor
final class BoardToolboxChecklistTests: XCTestCase {
    private func makeToolbox() async -> (BoardToolbox, BoardSession, UUID) {
        let session = BoardSession(store: InMemoryBoardStore())
        await session.load()
        await session.addCard(title: "Card", to: session.columns[0].id)
        return (BoardToolbox(board: session), session, session.allCards[0].id)
    }

    private func json(_ result: AIToolResult) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any])
    }

    func testAddToggleDeleteAndProgress() async throws {
        let (toolbox, session, card) = await makeToolbox()
        var result = await toolbox.call(name: "board_add_checklist_item", argumentsJSON: #"{"card_id":"\#(card.uuidString)","text":" Buy "}"#)
        XCTAssertFalse(result.isError, result.text)
        let added = try XCTUnwrap(json(result)["added"] as? [String: Any])
        XCTAssertEqual(added["text"] as? String, "Buy")
        XCTAssertEqual(added["done"] as? Bool, false)
        let itemID = try XCTUnwrap(added["id"] as? String)

        result = await toolbox.call(name: "board_toggle_checklist_item", argumentsJSON: #"{"item_id":"\#(itemID)"}"#)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(session.progress(of: card), 1)
        let progress = try XCTUnwrap(json(result)["progress"] as? [String: Int])
        XCTAssertEqual(progress, ["done": 1, "total": 1])

        result = await toolbox.call(name: "board_toggle_checklist_item", argumentsJSON: #"{"item_id":"\#(itemID)","done":true}"#)
        XCTAssertEqual(session.progress(of: card), 1, "done:true on a done item keeps it done")
        result = await toolbox.call(name: "board_toggle_checklist_item", argumentsJSON: #"{"item_id":"\#(itemID)","done":false}"#)
        XCTAssertEqual(session.progress(of: card), 0)

        result = await toolbox.call(name: "board_delete_checklist_item", argumentsJSON: #"{"item_id":"\#(itemID)"}"#)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertNil(session.progress(of: card))
    }

    func testCardJSONIncludesChecklistOnlyWhenPresent() async throws {
        let (toolbox, session, card) = await makeToolbox()
        var board = try json(await toolbox.call(name: "board_get_board", argumentsJSON: "{}"))
        var cards = try XCTUnwrap((board["columns"] as? [[String: Any]])?[0]["cards"] as? [[String: Any]])
        XCTAssertNil(cards[0]["checklist"])
        XCTAssertNil(cards[0]["progress"])

        await session.addChecklistItem(text: "a", to: card)
        await session.addChecklistItem(text: "b", to: card)
        await session.toggleChecklistItem(id: session.checklist(for: card)[0].id)
        board = try json(await toolbox.call(name: "board_get_board", argumentsJSON: "{}"))
        cards = try XCTUnwrap((board["columns"] as? [[String: Any]])?[0]["cards"] as? [[String: Any]])
        let items = try XCTUnwrap(cards[0]["checklist"] as? [[String: Any]])
        XCTAssertEqual(items.map { $0["text"] as? String }, ["a", "b"])
        XCTAssertEqual(items.map { $0["done"] as? Bool }, [true, false])
        XCTAssertEqual(cards[0]["progress"] as? [String: Int], ["done": 1, "total": 2])

        let found = try json(await toolbox.call(name: "board_search_cards", argumentsJSON: #"{"query":""}"#))
        let hit = try XCTUnwrap((found["cards"] as? [[String: Any]])?.first)
        XCTAssertNotNil(hit["checklist"])
    }

    func testErrors() async throws {
        let (toolbox, _, card) = await makeToolbox()
        var result = await toolbox.call(name: "board_add_checklist_item", argumentsJSON: #"{"card_id":"\#(card.uuidString)","text":"  "}"#)
        XCTAssertTrue(result.isError)
        result = await toolbox.call(name: "board_toggle_checklist_item", argumentsJSON: #"{"item_id":"\#(UUID().uuidString)"}"#)
        XCTAssertTrue(result.isError)
        result = await toolbox.call(name: "board_delete_checklist_item", argumentsJSON: #"{"item_id":"nope"}"#)
        XCTAssertTrue(result.isError)
        result = await toolbox.call(name: "board_toggle_checklist_item", argumentsJSON: #"{"item_id":"\#(UUID().uuidString)","done":"yes"}"#)
        XCTAssertTrue(result.isError)
    }

    func testUpdateAndCreateReturnChecklist() async throws {
        let (toolbox, session, card) = await makeToolbox()
        await session.addChecklistItem(text: "a", to: card)
        let result = await toolbox.call(name: "board_update_card", argumentsJSON: #"{"card_id":"\#(card.uuidString)","notes":"n"}"#)
        let updated = try XCTUnwrap(json(result)["updated"] as? [String: Any])
        XCTAssertEqual((updated["checklist"] as? [[String: Any]])?.count, 1)
    }
}
