import XCTest

@MainActor
final class ProjectSessionTests: XCTestCase {
    private let store = InMemoryProjectStore()
    private let date = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeSession() -> ProjectSession {
        ProjectSession(store: store, now: { [date] in date }, makeID: UUID.init)
    }

    func testDraftIsNotSavedAndTrimsTheName() async throws {
        let session = makeSession()
        let draft = session.draft(name: "  IDBi ")
        XCTAssertEqual(draft.name, "IDBi")
        XCTAssertTrue(session.projects.isEmpty)
        let stored = try await store.projects()
        XCTAssertTrue(stored.isEmpty)
    }

    func testAddNormalisesAndIgnoresBlankNames() async throws {
        let session = makeSession()
        await session.add(session.draft(name: "  "))
        XCTAssertTrue(session.projects.isEmpty)
        var project = session.draft(name: "Beta")
        project.repoPaths = [" /a ", "/a", "", "  ", "/b"]
        project.slackChannel = "  "
        await session.add(project)
        XCTAssertEqual(session.projects.first?.repoPaths, ["/a", "/b"])
        XCTAssertNil(session.projects.first?.slackChannel)
        let stored = try await store.projects()
        XCTAssertEqual(stored.first?.repoPaths, ["/a", "/b"])
    }

    func testListIsSortedByNameAndUpdateAndDeletePersist() async throws {
        let session = makeSession()
        await session.add(session.draft(name: "beta"))
        var alpha = session.draft(name: "Alpha")
        await session.add(alpha)
        XCTAssertEqual(session.projects.map(\.name), ["Alpha", "beta"])
        alpha.name = "Zed"
        await session.update(alpha)
        XCTAssertEqual(session.projects.map(\.name), ["beta", "Zed"])
        XCTAssertEqual(session.project(id: alpha.id)?.name, "Zed")
        await session.delete(id: alpha.id)
        let stored = try await store.projects()
        XCTAssertEqual(stored.map(\.name), ["beta"])
    }

    func testLoadReadsTheStore() async throws {
        let project = Project(id: UUID(), name: "P", repoPaths: [], slackChannel: nil, boardID: nil, notes: "", createdAt: date, updatedAt: date)
        try await store.save(project)
        let session = makeSession()
        await session.load()
        XCTAssertTrue(session.isLoaded)
        XCTAssertEqual(session.projects, [project])
    }
}

@MainActor
final class ProjectHierarchyTests: XCTestCase {
    private let store = InMemoryProjectStore()
    private var session: ProjectSession!

    override func setUp() async throws {
        session = ProjectSession(store: store, now: { Date(timeIntervalSince1970: 1_700_000_000) }, makeID: UUID.init)
    }

    @discardableResult
    private func add(_ name: String, parent: Project? = nil, repos: [String] = [], channel: String? = nil, board: UUID? = nil) async -> Project {
        var project = session.draft(name: name)
        project.parentID = parent?.id
        project.repoPaths = repos
        project.slackChannel = channel
        project.boardID = board
        await session.add(project)
        return project
    }

    func testPathTreeAndDescendants() async throws {
        let root = await add("Root")
        let zeta = await add("zeta", parent: root)
        let alpha = await add("Alpha", parent: root)
        let leaf = await add("Leaf", parent: alpha)
        let other = await add("Another")
        XCTAssertEqual(session.path(of: leaf.id), "Root › Alpha › Leaf")
        XCTAssertEqual(session.path(of: root.id), "Root")
        XCTAssertEqual(session.path(of: UUID()), "")
        let tree = session.tree
        XCTAssertEqual(tree.map(\.project.id), [other.id, root.id, alpha.id, leaf.id, zeta.id])
        XCTAssertEqual(tree.map(\.depth), [0, 0, 1, 2, 1])
        XCTAssertEqual(session.descendantIDs(of: root.id), [alpha.id, zeta.id, leaf.id])
        XCTAssertTrue(session.descendantIDs(of: leaf.id).isEmpty)
    }

    func testEffectiveInheritsFromNearestAncestor() async throws {
        let board = UUID()
        let root = await add("Root", repos: ["/r"], channel: "#root", board: board)
        let mid = await add("Mid", parent: root, channel: "#mid")
        let leaf = await add("Leaf", parent: mid)
        let effective = session.effective(try XCTUnwrap(session.project(id: leaf.id)))
        XCTAssertEqual(effective.repoPaths, ["/r"])
        XCTAssertEqual(effective.slackChannel, "#mid")
        XCTAssertEqual(effective.boardID, board)
        XCTAssertEqual(effective.id, leaf.id)
        let own = await add("Own", parent: root, repos: ["/own"])
        XCTAssertEqual(session.effective(own).repoPaths, ["/own"])
    }

    func testCycleIsRejectedAndUnknownParentCleared() async throws {
        let root = await add("Root")
        let child = await add("Child", parent: root)
        var cyclic = try XCTUnwrap(session.project(id: root.id))
        cyclic.parentID = child.id
        await session.update(cyclic)
        XCTAssertNil(session.project(id: root.id)?.parentID)
        cyclic.parentID = root.id
        await session.update(cyclic)
        XCTAssertNil(session.project(id: root.id)?.parentID)

        var dangling = try XCTUnwrap(session.project(id: child.id))
        dangling.parentID = UUID()
        await session.update(dangling)
        XCTAssertNil(session.project(id: child.id)?.parentID)
        let added = await add("New", parent: Project(id: UUID(), name: "x", repoPaths: [], slackChannel: nil, boardID: nil, notes: "",
                                                      createdAt: Date(), updatedAt: Date()))
        XCTAssertNil(session.project(id: added.id)?.parentID)
    }

    func testDeleteReparentsChildren() async throws {
        let root = await add("Root")
        let mid = await add("Mid", parent: root)
        let leaf = await add("Leaf", parent: mid)
        await session.delete(id: mid.id)
        XCTAssertEqual(session.project(id: leaf.id)?.parentID, root.id)
        let stored = try await store.projects()
        XCTAssertEqual(stored.first { $0.id == leaf.id }?.parentID, root.id)
        XCTAssertFalse(stored.contains { $0.id == mid.id })
        await session.delete(id: root.id)
        XCTAssertNil(session.project(id: leaf.id)?.parentID)
    }

    func testToolboxParentCreateUpdateAndCycle() async throws {
        let tools = ProjectToolbox(session: session)
        func object(_ result: AIToolResult) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any])
        }
        let root = try object(await tools.call(name: "project_create", argumentsJSON: #"{"name":"Root"}"#))
        let rootID = try XCTUnwrap(root["id"] as? String)
        XCTAssertTrue(root["parent_id"] is NSNull)
        let child = try object(await tools.call(name: "project_create", argumentsJSON: #"{"name":"Kid","parent_id":"\#(rootID)"}"#))
        let childID = try XCTUnwrap(child["id"] as? String)
        XCTAssertEqual(child["parent_id"] as? String, rootID)
        XCTAssertEqual(child["path"] as? String, "Root › Kid")

        let cycle = await tools.call(name: "project_update", argumentsJSON: #"{"project_id":"\#(rootID)","parent_id":"\#(childID)"}"#)
        XCTAssertTrue(cycle.isError)
        let selfParent = await tools.call(name: "project_update", argumentsJSON: #"{"project_id":"\#(rootID)","parent_id":"\#(rootID)"}"#)
        XCTAssertTrue(selfParent.isError)
        let unknown = await tools.call(name: "project_update", argumentsJSON: #"{"project_id":"\#(childID)","parent_id":"\#(UUID().uuidString)"}"#)
        XCTAssertTrue(unknown.isError)
        let cleared = try object(await tools.call(name: "project_update", argumentsJSON: #"{"project_id":"\#(childID)","parent_id":null}"#))
        XCTAssertTrue(cleared["parent_id"] is NSNull)
        XCTAssertEqual(cleared["path"] as? String, "Kid")
    }
}
