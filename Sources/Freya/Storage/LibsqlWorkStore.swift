// swiftlint:disable file_length
import Foundation
import Libsql

struct WorkStoreError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Adapter: `WorkStore` backed by libSQL (SQLite) through libsql-swift.
///
/// Always works against a local file. With a Turso `remote` it is an embedded replica: reads are local,
/// writes go to Turso, and `sync()` is called explicitly (on open and after each write) instead of polling.
/// A sync that fails after a write never loses the write: the error is remembered and `checkConnection()`
/// reports it. The SDK classes are not `Sendable`, so they are only touched from inside this actor.
actor LibsqlWorkStore: WorkStore, BoardStore, ChatHistoryStore, ChatSearchStore, ChecklistStore, AutomationStore, ProjectStore {
    static let schemaVersion = 11

    static var defaultPath: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Freya", isDirectory: true).appendingPathComponent("freya.db")
    }

    private let path: URL
    private let remote: (url: String, authToken: String)?
    private var opened: (database: Database, connection: Connection)?
    /// Last failed sync, cleared by the next success. `checkConnection()` retries and throws.
    private(set) var lastSyncError: String?
    private let dates = ISO8601DateFormatter()

    /// `remote == nil` (or an empty URL or token) keeps everything local. `path` is injectable for tests.
    init(path: URL = LibsqlWorkStore.defaultPath, remote: (url: String, authToken: String)? = nil) {
        self.path = path
        if let remote, !remote.url.isEmpty, !remote.authToken.isEmpty {
            self.remote = remote
        } else {
            self.remote = nil
        }
        dates.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }

    // MARK: - Connection

    func checkConnection() async throws {
        let (database, _) = try open()
        guard remote != nil else { return }
        do {
            try database.sync()
            lastSyncError = nil
        } catch {
            lastSyncError = "\(error)"
            throw WorkStoreError(message: "Turso sync failed: \(error)")
        }
    }

    private func open() throws -> (database: Database, connection: Connection) {
        if let opened { return opened }
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database: Database
        if let remote {
            database = try Database(path: path.path, url: remote.url, authToken: remote.authToken, syncInterval: 0)
            // A failed first sync must not make the local data unreachable; `checkConnection()` retries and throws.
            do { try database.sync() } catch { lastSyncError = "\(error)" }
        } else {
            database = try Database(path.path)
        }
        let connection = try database.connect()
        try migrate(connection)
        opened = (database, connection)
        return (database, connection)
    }

    /// Schema versions live in `PRAGMA user_version`. Add a `case` per version; each step runs in a transaction.
    private func migrate(_ connection: Connection) throws {
        var version = 0
        for row in try connection.query("PRAGMA user_version") { version = try row.getInt(0) }
        guard version <= Self.schemaVersion else {
            throw WorkStoreError(message: "Database schema v\(version) is newer than this app supports (v\(Self.schemaVersion)).")
        }
        while version < Self.schemaVersion {
            let transaction = try connection.transaction()
            do {
                switch version {
                case 0: try transaction.executeBatch(LibsqlSchema.v1)
                case 1: try transaction.executeBatch(LibsqlSchema.v2)
                case 2: try migrateV3(transaction)
                default:
                    guard let batch = LibsqlSchema.plainSteps[safe: version - 3] else {
                        throw WorkStoreError(message: "No migration from schema v\(version).")
                    }
                    try transaction.executeBatch(batch)
                }
                version += 1
                _ = try transaction.execute("PRAGMA user_version = \(version)")
            } catch {
                transaction.rollback()
                throw error
            }
            transaction.commit()
        }
    }

    /// v3: boards. Existing columns move to a default "Personal" board; with no columns nothing is created
    /// (the board session seeds a board on first load).
    private func migrateV3(_ transaction: Transaction) throws {
        try transaction.executeBatch(LibsqlSchema.v3)
        var hasColumns = false
        for row in try transaction.query("SELECT COUNT(*) FROM board_columns") { hasColumns = try row.getInt(0) > 0 }
        guard hasColumns else { return }
        let boardID = UUID().uuidString, now = text(Date())
        _ = try transaction.execute(
            "INSERT INTO boards (id, title, color_hex, position, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?)",
            [boardID, "Personal", Value.null, 0, now, now])
        _ = try transaction.execute("UPDATE board_columns SET board_id = ?", [boardID])
    }

    // MARK: - Work entries

    func workEntries() async throws -> [WorkEntry] {
        let rows = try open().connection.query(
            "SELECT id, started_at, ended_at, project, summary, created_at, updated_at FROM work_entries ORDER BY started_at DESC, id")
        return try rows.map { row in
            WorkEntry(id: try uuid(row, 0), startedAt: try date(row, 1), endedAt: try optionalDate(row, 2),
                      project: try row.getString(3), summary: try row.getString(4),
                      createdAt: try date(row, 5), updatedAt: try date(row, 6))
        }
    }

    func save(_ entry: WorkEntry) async throws {
        try write("""
            INSERT INTO work_entries (id, started_at, ended_at, project, summary, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET started_at = excluded.started_at, ended_at = excluded.ended_at,
                project = excluded.project, summary = excluded.summary, updated_at = excluded.updated_at
            """,
            [entry.id.uuidString, text(entry.startedAt), optionalText(entry.endedAt), entry.project, entry.summary,
             text(entry.createdAt), text(entry.updatedAt)])
    }

    func deleteWorkEntry(id: UUID) async throws {
        try write("DELETE FROM work_entries WHERE id = ?", [id.uuidString])
    }

    // MARK: - Tasks

    func tasks() async throws -> [TaskItem] {
        let rows = try open().connection.query(
            "SELECT id, title, notes, status, priority, due_date, created_at, updated_at FROM tasks ORDER BY priority DESC, created_at ASC, id")
        return try rows.map { row in
            let rawStatus = try row.getString(3)
            guard let status = TaskStatus(rawValue: rawStatus) else { throw WorkStoreError(message: "Unknown task status: \(rawStatus)") }
            return TaskItem(id: try uuid(row, 0), title: try row.getString(1), notes: try row.getString(2), status: status,
                            priority: try row.getInt(4), dueDate: try optionalDate(row, 5),
                            createdAt: try date(row, 6), updatedAt: try date(row, 7))
        }
    }

    func save(_ task: TaskItem) async throws {
        try write("""
            INSERT INTO tasks (id, title, notes, status, priority, due_date, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET title = excluded.title, notes = excluded.notes, status = excluded.status,
                priority = excluded.priority, due_date = excluded.due_date, updated_at = excluded.updated_at
            """,
            [task.id.uuidString, task.title, task.notes, task.status.rawValue, task.priority, optionalText(task.dueDate),
             text(task.createdAt), text(task.updatedAt)])
    }

    func deleteTask(id: UUID) async throws {
        try write("DELETE FROM tasks WHERE id = ?", [id.uuidString])
    }

    // MARK: - Cron jobs

    func cronJobs() async throws -> [CronJob] {
        let rows = try open().connection.query("""
            SELECT id, name, expression, action_kind, payload, enabled, last_run_at, created_at, updated_at
            FROM cron_jobs ORDER BY created_at ASC, id
            """)
        return try rows.map { row in
            let kind = try row.getString(3)
            guard let action = CronAction(kind: kind, payload: try row.getString(4)) else {
                throw WorkStoreError(message: "Unknown cron action kind: \(kind)")
            }
            return CronJob(id: try uuid(row, 0), name: try row.getString(1), expression: try row.getString(2), action: action,
                           enabled: try row.getInt(5) != 0, lastRunAt: try optionalDate(row, 6),
                           createdAt: try date(row, 7), updatedAt: try date(row, 8))
        }
    }

    func save(_ job: CronJob) async throws {
        try write("""
            INSERT INTO cron_jobs (id, name, expression, action_kind, payload, enabled, last_run_at, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET name = excluded.name, expression = excluded.expression,
                action_kind = excluded.action_kind, payload = excluded.payload, enabled = excluded.enabled,
                last_run_at = excluded.last_run_at, updated_at = excluded.updated_at
            """,
            [job.id.uuidString, job.name, job.expression, job.action.kind, job.action.payload, job.enabled ? 1 : 0,
             optionalText(job.lastRunAt), text(job.createdAt), text(job.updatedAt)])
    }

    func deleteCronJob(id: UUID) async throws {
        try write("DELETE FROM cron_jobs WHERE id = ?", [id.uuidString])
    }

    // MARK: - Board

    func boards() async throws -> [Board] {
        let rows = try open().connection.query("""
            SELECT id, title, color_hex, position, created_at, updated_at, parent_id FROM boards ORDER BY position ASC, id
            """)
        return try rows.map { row in
            Board(id: try uuid(row, 0), title: try row.getString(1), colorHex: try optionalString(row, 2),
                  position: try row.getInt(3), parentID: try optionalString(row, 6).flatMap { UUID(uuidString: $0) },
                  createdAt: try date(row, 4), updatedAt: try date(row, 5))
        }
    }

    func save(_ board: Board) async throws {
        try write("""
            INSERT INTO boards (id, title, color_hex, position, created_at, updated_at, parent_id) VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET title = excluded.title, color_hex = excluded.color_hex,
                position = excluded.position, updated_at = excluded.updated_at, parent_id = excluded.parent_id
            """,
            [board.id.uuidString, board.title, optionalValue(board.colorHex), board.position,
             text(board.createdAt), text(board.updatedAt), optionalValue(board.parentID?.uuidString)])
    }

    func deleteBoard(id: UUID) async throws {
        try writeAll([
            ("""
                DELETE FROM checklist_items WHERE card_id IN (SELECT id FROM board_cards WHERE column_id IN
                    (SELECT id FROM board_columns WHERE board_id = ?))
                """, [id.uuidString]),
            ("DELETE FROM board_cards WHERE column_id IN (SELECT id FROM board_columns WHERE board_id = ?)", [id.uuidString]),
            ("DELETE FROM board_columns WHERE board_id = ?", [id.uuidString]),
            ("DELETE FROM boards WHERE id = ?", [id.uuidString])
        ])
    }

    func columns() async throws -> [BoardColumn] {
        let rows = try open().connection.query("""
            SELECT id, board_id, title, color_hex, position, is_done, wip_limit, created_at, updated_at
            FROM board_columns ORDER BY board_id ASC, position ASC, id
            """)
        return try rows.map { row in
            BoardColumn(id: try uuid(row, 0), boardID: try uuid(row, 1), title: try row.getString(2),
                        colorHex: try optionalString(row, 3), position: try row.getInt(4), isDone: try row.getInt(5) != 0,
                        wipLimit: try optionalInt(row, 6), createdAt: try date(row, 7), updatedAt: try date(row, 8))
        }
    }

    func save(_ column: BoardColumn) async throws {
        try write("""
            INSERT INTO board_columns (id, board_id, title, color_hex, position, is_done, wip_limit, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET board_id = excluded.board_id, title = excluded.title, color_hex = excluded.color_hex,
                position = excluded.position, is_done = excluded.is_done, wip_limit = excluded.wip_limit,
                updated_at = excluded.updated_at
            """,
            [column.id.uuidString, column.boardID.uuidString, column.title, optionalValue(column.colorHex), column.position, column.isDone ? 1 : 0,
             optionalValue(column.wipLimit), text(column.createdAt), text(column.updatedAt)])
    }

    func deleteColumn(id: UUID) async throws {
        try writeAll([
            ("DELETE FROM checklist_items WHERE card_id IN (SELECT id FROM board_cards WHERE column_id = ?)", [id.uuidString]),
            ("DELETE FROM board_cards WHERE column_id = ?", [id.uuidString]),
            ("DELETE FROM board_columns WHERE id = ?", [id.uuidString])
        ])
    }

    func cards() async throws -> [BoardCard] {
        let rows = try open().connection.query("""
            SELECT id, column_id, title, notes, priority, due_date, labels, position, created_at, updated_at
            FROM board_cards ORDER BY column_id ASC, position ASC, id
            """)
        return try rows.map { row in
            BoardCard(id: try uuid(row, 0), columnID: try uuid(row, 1), title: try row.getString(2), notes: try row.getString(3),
                      priority: try row.getInt(4), dueDate: try optionalDate(row, 5), labels: try labels(row, 6),
                      position: try row.getInt(7), createdAt: try date(row, 8), updatedAt: try date(row, 9))
        }
    }

    func save(_ card: BoardCard) async throws {
        try write("""
            INSERT INTO board_cards (id, column_id, title, notes, priority, due_date, labels, position, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET column_id = excluded.column_id, title = excluded.title, notes = excluded.notes,
                priority = excluded.priority, due_date = excluded.due_date, labels = excluded.labels,
                position = excluded.position, updated_at = excluded.updated_at
            """,
            [card.id.uuidString, card.columnID.uuidString, card.title, card.notes, card.priority, optionalText(card.dueDate),
             try encodeLabels(card.labels), card.position, text(card.createdAt), text(card.updatedAt)])
    }

    func deleteCard(id: UUID) async throws {
        try writeAll([
            ("DELETE FROM checklist_items WHERE card_id = ?", [id.uuidString]),
            ("DELETE FROM board_cards WHERE id = ?", [id.uuidString])
        ])
    }

    // MARK: - Checklist

    func checklistItems() async throws -> [ChecklistItem] {
        let rows = try open().connection.query("""
            SELECT id, card_id, text, is_done, position, created_at, updated_at
            FROM checklist_items ORDER BY card_id ASC, position ASC, id
            """)
        return try rows.map { row in
            ChecklistItem(id: try uuid(row, 0), cardID: try uuid(row, 1), text: try row.getString(2),
                          isDone: try row.getInt(3) != 0, position: try row.getInt(4),
                          createdAt: try date(row, 5), updatedAt: try date(row, 6))
        }
    }

    func save(_ item: ChecklistItem) async throws {
        try write("""
            INSERT INTO checklist_items (id, card_id, text, is_done, position, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET card_id = excluded.card_id, text = excluded.text, is_done = excluded.is_done,
                position = excluded.position, updated_at = excluded.updated_at
            """,
            [item.id.uuidString, item.cardID.uuidString, item.text, item.isDone ? 1 : 0, item.position,
             text(item.createdAt), text(item.updatedAt)])
    }

    func deleteChecklistItem(id: UUID) async throws {
        try write("DELETE FROM checklist_items WHERE id = ?", [id.uuidString])
    }

    func deleteChecklistItems(cardID: UUID) async throws {
        try write("DELETE FROM checklist_items WHERE card_id = ?", [cardID.uuidString])
    }

    // MARK: - Chat history

    func conversations() async throws -> [ConversationRecord] {
        let rows = try open().connection.query(
            "SELECT id, title, created_at, updated_at FROM conversations ORDER BY updated_at DESC, id DESC")
        return try rows.map { row in
            ConversationRecord(id: try uuid(row, 0), title: try row.getString(1),
                               createdAt: try date(row, 2), updatedAt: try date(row, 3))
        }
    }

    func save(_ conversation: ConversationRecord) async throws {
        try write("""
            INSERT INTO conversations (id, title, created_at, updated_at) VALUES (?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET title = excluded.title, updated_at = excluded.updated_at
            """,
            [conversation.id.uuidString, conversation.title, text(conversation.createdAt), text(conversation.updatedAt)])
    }

    func deleteConversation(id: UUID) async throws {
        try writeAll([
            ("DELETE FROM chat_messages WHERE conversation_id = ?", [id.uuidString]),
            ("DELETE FROM conversations WHERE id = ?", [id.uuidString])
        ])
    }

    func messages(conversationID: UUID) async throws -> [StoredMessage] {
        let rows = try open().connection.query("""
            SELECT id, conversation_id, role, body, created_at, context FROM chat_messages
            WHERE conversation_id = ? ORDER BY created_at ASC, id ASC
            """, [conversationID.uuidString])
        return try rows.map { row in
            StoredMessage(id: try uuid(row, 0), conversationID: try uuid(row, 1), role: try row.getString(2),
                          text: try row.getString(3), createdAt: try date(row, 4), context: try optionalString(row, 5))
        }
    }

    func save(_ message: StoredMessage) async throws {
        try write("""
            INSERT INTO chat_messages (id, conversation_id, role, body, created_at, context) VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET conversation_id = excluded.conversation_id, role = excluded.role,
                body = excluded.body, context = excluded.context
            """,
            [message.id.uuidString, message.conversationID.uuidString, message.role, message.text, text(message.createdAt),
             optionalValue(message.context)])
    }

    /// Full-text search through the FTS5 index (`chat_messages_fts`, kept in sync by triggers). Each word is a prefix
    /// term and the words are ORed; `rank` (bm25) puts the messages that match more, and rarer, words first.
    func searchMessages(query: String, limit: Int) async throws -> [ChatSearchHit] {
        let terms = ChatSearchQuery.terms(query)
        guard !terms.isEmpty, limit > 0 else { return [] }
        let match = terms.map { "\"\($0)\"*" }.joined(separator: " OR ")
        let rows = try open().connection.query("""
            SELECT m.conversation_id, c.title, m.role, m.created_at, snippet(chat_messages_fts, 0, '', '', '…', 24)
            FROM chat_messages_fts
            JOIN chat_messages m ON m.id = chat_messages_fts.message_id
            JOIN conversations c ON c.id = m.conversation_id
            WHERE chat_messages_fts MATCH ? AND m.role <> 'error'
            ORDER BY rank LIMIT ?
            """, [match, limit])
        return try rows.map { row in
            ChatSearchHit(conversationID: try uuid(row, 0), title: try row.getString(1), role: try row.getString(2),
                          at: try date(row, 3), snippet: try row.getString(4))
        }
    }

    // MARK: - Helpers
    /// Runs a write locally, then syncs. A sync failure is remembered, not thrown: the local write already happened.
    private func write(_ sql: String, _ params: [ValueRepresentable]) throws {
        let (database, connection) = try open()
        _ = try connection.execute(sql, params)
        syncAfterWrite(database)
    }

    /// Runs several statements in one transaction (all or nothing), then syncs like `write`.
    private func writeAll(_ statements: [(sql: String, params: [ValueRepresentable])]) throws {
        let (database, connection) = try open()
        let transaction = try connection.transaction()
        do {
            for statement in statements { _ = try transaction.execute(statement.sql, statement.params) }
        } catch {
            transaction.rollback()
            throw error
        }
        transaction.commit()
        syncAfterWrite(database)
    }

    private func syncAfterWrite(_ database: Database) {
        guard remote != nil else { return }
        do {
            try database.sync()
            lastSyncError = nil
        } catch {
            lastSyncError = "\(error)"
        }
    }

    private func text(_ date: Date) -> String { dates.string(from: date) }
    private func optionalText(_ date: Date?) -> ValueRepresentable { date.map { dates.string(from: $0) } ?? Value.null }
    private func optionalValue(_ value: String?) -> ValueRepresentable { value.map { $0 as ValueRepresentable } ?? Value.null }
    private func optionalValue(_ value: Int?) -> ValueRepresentable { value.map { $0 as ValueRepresentable } ?? Value.null }

    private func encodeJSON<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decodeJSON<T: Decodable>(_ row: Row, _ index: Int32) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(try row.getString(index).utf8))
    }

    private func encodeLabels(_ labels: [String]) throws -> String {
        String(decoding: try JSONEncoder().encode(labels), as: UTF8.self)
    }

    private func labels(_ row: Row, _ index: Int32) throws -> [String] {
        try JSONDecoder().decode([String].self, from: Data(try row.getString(index).utf8))
    }

    private func optionalString(_ row: Row, _ index: Int32) throws -> String? {
        if case .null = try row.get(index) { return nil }
        return try row.getString(index)
    }

    private func optionalInt(_ row: Row, _ index: Int32) throws -> Int? {
        if case .null = try row.get(index) { return nil }
        return try row.getInt(index)
    }

    private func uuid(_ row: Row, _ index: Int32) throws -> UUID {
        let raw = try row.getString(index)
        guard let id = UUID(uuidString: raw) else { throw WorkStoreError(message: "Invalid UUID in database: \(raw)") }
        return id
    }

    private func date(_ row: Row, _ index: Int32) throws -> Date {
        let raw = try row.getString(index)
        guard let date = dates.date(from: raw) else { throw WorkStoreError(message: "Invalid date in database: \(raw)") }
        return date
    }

    private func optionalDate(_ row: Row, _ index: Int32) throws -> Date? {
        if case .null = try row.get(index) { return nil }
        return try date(row, index)
    }
}

extension LibsqlWorkStore {
    // MARK: - Automations

    func automations() async throws -> [Automation] {
        let rows = try open().connection.query("""
            SELECT id, title, schedule_json, action_json, deliveries_json, tool_policy, project_id, is_enabled, shortcut_name,
                   last_run_at, last_result, last_error, created_at, updated_at, parameters_json, allowed_tools_json
            FROM automations ORDER BY created_at ASC, id
            """)
        return try rows.map { row in
            // "readAndSend" existed briefly; those rows become read-only (the user picks tools under Custom).
            let rawPolicy = try row.getString(5) == "readAndSend" ? ToolPolicy.readOnly.rawValue : try row.getString(5)
            guard let policy = ToolPolicy(rawValue: rawPolicy) else {
                throw WorkStoreError(message: "Invalid tool policy in database: \(rawPolicy)")
            }
            return Automation(
                id: try uuid(row, 0), title: try row.getString(1),
                schedule: try decodeJSON(row, 2), action: try decodeJSON(row, 3), deliveries: try decodeJSON(row, 4),
                toolPolicy: policy, projectID: try optionalString(row, 6).flatMap { UUID(uuidString: $0) },
                isEnabled: try row.getInt(7) != 0, shortcutName: try optionalString(row, 8),
                lastRunAt: try optionalDate(row, 9), lastResult: try optionalString(row, 10), lastError: try optionalString(row, 11),
                parameters: try optionalString(row, 14).flatMap { try? JSONDecoder().decode([AutomationParameter].self, from: Data($0.utf8)) } ?? [],
                allowedTools: try optionalString(row, 15).flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) },
                createdAt: try date(row, 12), updatedAt: try date(row, 13))
        }
    }

    func save(_ automation: Automation) async throws {
        try write("""
            INSERT INTO automations (id, title, schedule_json, action_json, deliveries_json, tool_policy, project_id, is_enabled,
                shortcut_name, last_run_at, last_result, last_error, created_at, updated_at, parameters_json,
                allowed_tools_json)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET title = excluded.title, schedule_json = excluded.schedule_json,
                action_json = excluded.action_json, deliveries_json = excluded.deliveries_json, tool_policy = excluded.tool_policy,
                project_id = excluded.project_id, is_enabled = excluded.is_enabled, shortcut_name = excluded.shortcut_name,
                last_run_at = excluded.last_run_at, last_result = excluded.last_result, last_error = excluded.last_error,
                updated_at = excluded.updated_at, parameters_json = excluded.parameters_json,
                allowed_tools_json = excluded.allowed_tools_json
            """,
            [automation.id.uuidString, automation.title, try encodeJSON(automation.schedule), try encodeJSON(automation.action),
             try encodeJSON(automation.deliveries), automation.toolPolicy.rawValue, optionalValue(automation.projectID?.uuidString),
             automation.isEnabled ? 1 : 0, optionalValue(automation.shortcutName), optionalText(automation.lastRunAt),
             optionalValue(automation.lastResult), optionalValue(automation.lastError),
             text(automation.createdAt), text(automation.updatedAt), try encodeJSON(automation.parameters),
             optionalValue(try automation.allowedTools.map { try encodeJSON($0) })])
    }

    func deleteAutomation(id: UUID) async throws {
        try write("DELETE FROM automations WHERE id = ?", [id.uuidString])
    }

    // MARK: - Projects

    func projects() async throws -> [Project] {
        let rows = try open().connection.query("""
            SELECT id, name, repo_paths_json, slack_channel, board_id, notes, created_at, updated_at, parent_id
            FROM projects ORDER BY lower(name) ASC, id
            """)
        return try rows.map { row in
            Project(id: try uuid(row, 0), name: try row.getString(1), repoPaths: try decodeJSON(row, 2),
                    slackChannel: try optionalString(row, 3), boardID: try optionalString(row, 4).flatMap { UUID(uuidString: $0) },
                    parentID: try optionalString(row, 8).flatMap { UUID(uuidString: $0) },
                    notes: try row.getString(5), createdAt: try date(row, 6), updatedAt: try date(row, 7))
        }
    }

    func save(_ project: Project) async throws {
        try write("""
            INSERT INTO projects (id, name, repo_paths_json, slack_channel, board_id, notes, created_at, updated_at, parent_id)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET name = excluded.name, repo_paths_json = excluded.repo_paths_json,
                slack_channel = excluded.slack_channel, board_id = excluded.board_id, notes = excluded.notes,
                updated_at = excluded.updated_at, parent_id = excluded.parent_id
            """,
            [project.id.uuidString, project.name, try encodeJSON(project.repoPaths), optionalValue(project.slackChannel),
             optionalValue(project.boardID?.uuidString), project.notes, text(project.createdAt), text(project.updatedAt),
             optionalValue(project.parentID?.uuidString)])
    }

    func deleteProject(id: UUID) async throws {
        try write("DELETE FROM projects WHERE id = ?", [id.uuidString])
    }
}

/// SQL per schema version.
extension LibsqlWorkStore: CardActivityStore {
    func record(_ events: [CardActivity]) async throws {
        guard !events.isEmpty else { return }
        let sql = """
            INSERT OR IGNORE INTO card_events (id, card_id, board_id, kind, from_value, to_value, to_is_done, at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """
        try writeAll(events.map { event in
            let params: [ValueRepresentable] = [
                event.id.uuidString, event.cardID.uuidString, optionalValue(event.boardID?.uuidString), event.kind.rawValue,
                optionalValue(event.from), optionalValue(event.to), event.toIsDone ? 1 : 0, text(event.at)
            ]
            return (sql, params)
        })
    }

    func activity(cardID: UUID, limit: Int) async throws -> [CardActivity] {
        let rows = try open().connection.query("""
            SELECT id, card_id, board_id, kind, from_value, to_value, to_is_done, at FROM card_events
            WHERE card_id = '\(cardID.uuidString)' ORDER BY at DESC, id LIMIT \(max(limit, 1))
            """)
        return try rows.compactMap(activity(from:))
    }

    func activity(since date: Date) async throws -> [CardActivity] {
        let rows = try open().connection.query("""
            SELECT id, card_id, board_id, kind, from_value, to_value, to_is_done, at FROM card_events
            WHERE at >= '\(text(date))' ORDER BY at ASC, id
            """)
        return try rows.compactMap(activity(from:))
    }

    /// Rows with an unknown `kind` (written by a newer app) are skipped instead of failing the whole read.
    private func activity(from row: Row) throws -> CardActivity? {
        guard let kind = CardActivity.Kind(rawValue: try row.getString(3)) else { return nil }
        return CardActivity(id: try uuid(row, 0), cardID: try uuid(row, 1),
                            boardID: try optionalString(row, 2).flatMap(UUID.init(uuidString:)), kind: kind,
                            from: try optionalString(row, 4), to: try optionalString(row, 5),
                            toIsDone: try row.getInt(6) != 0, at: try date(row, 7))
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) && index >= 0 ? self[index] : nil }
}

enum LibsqlSchema {
    /// Migrations from v3 on that are plain SQL batches: `plainSteps[0]` takes v3 to v4.
    static var plainSteps: [String] { [v4, v5, v6, v7, v8, v9, v10, v11] }

    static let v1 = """
        CREATE TABLE IF NOT EXISTS work_entries (
            id TEXT PRIMARY KEY,
            started_at TEXT NOT NULL,
            ended_at TEXT,
            project TEXT NOT NULL,
            summary TEXT NOT NULL,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS tasks (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            notes TEXT NOT NULL,
            status TEXT NOT NULL,
            priority INTEGER NOT NULL,
            due_date TEXT,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS cron_jobs (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            expression TEXT NOT NULL,
            action_kind TEXT NOT NULL,
            payload TEXT NOT NULL,
            enabled INTEGER NOT NULL,
            last_run_at TEXT,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_work_entries_started_at ON work_entries(started_at);
        CREATE INDEX IF NOT EXISTS idx_tasks_status ON tasks(status);
        """
    static let v2 = """
        CREATE TABLE IF NOT EXISTS board_columns (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            color_hex TEXT,
            position INTEGER NOT NULL,
            is_done INTEGER NOT NULL,
            wip_limit INTEGER,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS board_cards (
            id TEXT PRIMARY KEY,
            column_id TEXT NOT NULL,
            title TEXT NOT NULL,
            notes TEXT NOT NULL,
            priority INTEGER NOT NULL,
            due_date TEXT,
            labels TEXT NOT NULL,
            position INTEGER NOT NULL,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS conversations (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS chat_messages (
            id TEXT PRIMARY KEY,
            conversation_id TEXT NOT NULL,
            role TEXT NOT NULL,
            body TEXT NOT NULL,
            created_at TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_board_columns_position ON board_columns(position);
        CREATE INDEX IF NOT EXISTS idx_board_cards_column_position ON board_cards(column_id, position);
        CREATE INDEX IF NOT EXISTS idx_conversations_updated_at ON conversations(updated_at);
        CREATE INDEX IF NOT EXISTS idx_chat_messages_conversation ON chat_messages(conversation_id, created_at);
        """
    static let v3 = """
        CREATE TABLE IF NOT EXISTS boards (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            color_hex TEXT,
            position INTEGER NOT NULL,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL
        );
        ALTER TABLE board_columns ADD COLUMN board_id TEXT NOT NULL DEFAULT '';
        CREATE INDEX IF NOT EXISTS idx_boards_position ON boards(position);
        CREATE INDEX IF NOT EXISTS idx_board_columns_board ON board_columns(board_id, position);
        """
    /// v4: sub-boards. `parent_id` is nullable, so every existing board stays a top-level board.
    static let v4 = """
        ALTER TABLE boards ADD COLUMN parent_id TEXT;
        CREATE INDEX IF NOT EXISTS idx_boards_parent ON boards(parent_id, position);
        """
    /// v5: per-card checklist.
    static let v5 = """
        CREATE TABLE IF NOT EXISTS checklist_items (
            id TEXT PRIMARY KEY,
            card_id TEXT NOT NULL,
            text TEXT NOT NULL,
            is_done INTEGER NOT NULL,
            position INTEGER NOT NULL,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_checklist_items_card ON checklist_items(card_id, position);
        """
    /// v11: append-only trail of what happens to the cards (metrics). No foreign keys: events outlive their card.
    static let v11 = """
        CREATE TABLE IF NOT EXISTS card_events (
            id TEXT PRIMARY KEY,
            card_id TEXT NOT NULL,
            board_id TEXT,
            kind TEXT NOT NULL,
            from_value TEXT,
            to_value TEXT,
            to_is_done INTEGER NOT NULL DEFAULT 0,
            at TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_card_events_card ON card_events(card_id, at);
        CREATE INDEX IF NOT EXISTS idx_card_events_at ON card_events(at);
        """
    /// v10: full-text index of the chat messages (the assistant's memory search). The index only stores `body`;
    /// triggers keep it in step with `chat_messages`, and the first INSERT indexes the messages that already exist.
    static let v10 = """
        CREATE VIRTUAL TABLE IF NOT EXISTS chat_messages_fts USING fts5(
            body, message_id UNINDEXED, tokenize = 'unicode61 remove_diacritics 2'
        );
        INSERT INTO chat_messages_fts (body, message_id) SELECT body, id FROM chat_messages;
        CREATE TRIGGER IF NOT EXISTS chat_messages_fts_insert AFTER INSERT ON chat_messages BEGIN
            INSERT INTO chat_messages_fts (body, message_id) VALUES (new.body, new.id);
        END;
        CREATE TRIGGER IF NOT EXISTS chat_messages_fts_delete AFTER DELETE ON chat_messages BEGIN
            DELETE FROM chat_messages_fts WHERE message_id = old.id;
        END;
        CREATE TRIGGER IF NOT EXISTS chat_messages_fts_update AFTER UPDATE OF body ON chat_messages BEGIN
            DELETE FROM chat_messages_fts WHERE message_id = old.id;
            INSERT INTO chat_messages_fts (body, message_id) VALUES (new.body, new.id);
        END;
        """
    /// v9: sub-projects. `parent_id` is nullable, so every existing project stays top-level.
    static let v9 = """
        ALTER TABLE projects ADD COLUMN parent_id TEXT;
        """
    /// v8: an automation can pick its tools one by one.
    static let v8 = """
        ALTER TABLE automations ADD COLUMN allowed_tools_json TEXT;
        """
    /// v7: the hidden context of a chat message (how an automation produced it) and the parameters of an automation.
    static let v7 = """
        ALTER TABLE chat_messages ADD COLUMN context TEXT;
        ALTER TABLE automations ADD COLUMN parameters_json TEXT;
        """
    /// v6: automations and projects. Structured fields are JSON text.
    static let v6 = """
        CREATE TABLE IF NOT EXISTS automations (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            schedule_json TEXT NOT NULL,
            action_json TEXT NOT NULL,
            deliveries_json TEXT NOT NULL,
            tool_policy TEXT NOT NULL,
            project_id TEXT,
            is_enabled INTEGER NOT NULL,
            shortcut_name TEXT,
            last_run_at TEXT,
            last_result TEXT,
            last_error TEXT,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS projects (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            repo_paths_json TEXT NOT NULL,
            slack_channel TEXT,
            board_id TEXT,
            notes TEXT NOT NULL,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_automations_created ON automations(created_at);
        CREATE INDEX IF NOT EXISTS idx_projects_name ON projects(name);
        """
}
