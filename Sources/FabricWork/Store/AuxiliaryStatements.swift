internal import FabricStore

/// Intent watches, tombstones, failures and job progress.
enum WorkSQL {
    /// Writes `intent_watch` rows.
    /// Inserts one watch.
    /// Intent ID, scope text, input kind name.
    static let insertWatch: some StoreStatement<Parameters<[UInt8], String, String>> = WorkModule.statement(
        "INSERT INTO intent_watch (intent_id, scope, kind) VALUES (?, ?, ?) ON CONFLICT DO NOTHING"
    )

    /// Deletes an intent's watches.
    /// Binds the intent ID.
    static let deleteWatch: some StoreStatement<[UInt8]> = WorkModule.statement("DELETE FROM intent_watch WHERE intent_id = ?")

    /// Reads every watch.
    /// All rows.
    static let allWatches: some StoreQuery<NoBindings, WatchRow> = WorkModule.query("SELECT intent_id, scope, kind FROM intent_watch")

    /// Reads tombstones.
    /// Every tombstoned command ID.
    static let tombstones: some StoreQuery<NoBindings, [UInt8]> = WorkModule.query("SELECT command_id FROM imported_command")

    /// Whether a command was imported.
    /// The number of tombstones of one command (0 or 1).
    /// Binds the command ID.
    static let tombstoneCount: some StoreQuery<[UInt8], Int64> = WorkModule.query("SELECT count(*) FROM imported_command WHERE command_id = ?")

    /// Reads the failure class an intent's last failed attempt recorded (`intent.last_failure`).
    /// The recorded class name of one intent, absent when its current step has not failed.
    /// Binds the intent ID.
    static let lastFailure: some StoreQuery<[UInt8], String> = WorkModule.query(
        "SELECT last_failure FROM intent WHERE intent_id = ? AND last_failure IS NOT NULL"
    )

    /// Writes `job_mark` rows (DC 5.1).
    /// Inserts a mark, keeping the more urgent priority of an existing one.
    /// Job, item, priority.
    static let upsertJobMark: some StoreStatement<Parameters<String, [UInt8], Int64>> = WorkModule.statement(
        """
        INSERT INTO job_mark (job, item, priority) VALUES (?, ?, ?)
        ON CONFLICT (job, item) DO UPDATE SET priority = min(priority, excluded.priority)
        """
    )

    /// Deletes one `job_mark` row.
    /// Job, item.
    static let deleteJobMark: some StoreStatement<Parameters<String, [UInt8]>> = WorkModule.statement(
        "DELETE FROM job_mark WHERE job = ? AND item = ?"
    )

    /// Reads the most urgent marks of a job.
    /// Marks in priority order, limited.
    /// Job, limit.
    static let nextJobMark: some StoreQuery<Parameters<String, Int64>, JobMark> = WorkModule.query(
        "SELECT item, priority FROM job_mark WHERE job = ? ORDER BY priority, item LIMIT ?"
    )
}

/// One `intent_watch` row.
struct WatchRow: SQLRowDecodable, Sendable, Hashable {
    /// The awaiting intent.
    let intent: IntentID
    /// The watched scope text (`DirtyScope.encoded`, or `*` for every commit).
    let scope: String
    /// The watched input kind name (or `*` for every commit).
    let kind: String

    /// Decodes `intent_id, scope, kind`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let rawIntent = try row.blob(0)
        scope = try row.text(1)
        kind = try row.text(2)
        do {
            intent = try IntentID(bytes: rawIntent)
        } catch {
            throw row.failure(0, .outOfRange)
        }
    }
}

/// Writes `imported_command` tombstones (backbone 4.2, attack R1-IC-10).
enum TombstoneStatement: WorkStatement {
    /// Inserts a tombstone stamped with the importing commit.
    case insert
    /// Deletes a tombstone whose inbox row a later pass found gone.
    case delete

    /// The command ID.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .insert:
            """
            INSERT INTO imported_command (command_id, imported_commit)
            VALUES (?, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
            """
        case .delete:
            "DELETE FROM imported_command WHERE command_id = ?"
        }
    }
}
