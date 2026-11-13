internal import FabricCore
internal import FabricStore

/// Writes `intent_watch` rows.
enum WatchStatement: StoreStatement {
    /// Inserts one watch.
    case insert

    /// Intent ID, scope text, input kind name.
    typealias Bindings = Parameters<[UInt8], String, String>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO intent_watch (intent_id, scope, kind) VALUES (?, ?, ?) ON CONFLICT DO NOTHING"
    }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Deletes an intent's watches.
enum WatchDeleteStatement: StoreStatement {
    /// By intent.
    case ofIntent

    /// The intent ID.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString { "DELETE FROM intent_watch WHERE intent_id = ?" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Reads every watch.
enum WatchAllQuery: StoreQuery {
    /// All rows.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One watch.
    typealias Row = WatchRow

    /// The SQL.
    var sql: StaticString { "SELECT intent_id, scope, kind FROM intent_watch" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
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
enum TombstoneStatement: StoreStatement {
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
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Reads tombstones.
enum TombstoneQuery: StoreQuery {
    /// Every tombstoned command ID.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One command ID.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT command_id FROM imported_command" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Whether a command was imported.
enum TombstonePresenceQuery: StoreQuery {
    /// The number of tombstones of one command (0 or 1).
    case count

    /// The command ID.
    typealias Bindings = [UInt8]
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM imported_command WHERE command_id = ?" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Reads the failure class an intent's last failed attempt recorded (`intent.last_failure`).
enum IntentLastFailureQuery: StoreQuery {
    /// The recorded class name of one intent, absent when its current step has not failed.
    case byID

    /// The intent ID.
    typealias Bindings = [UInt8]
    /// The class name as stored.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT last_failure FROM intent WHERE intent_id = ? AND last_failure IS NOT NULL" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Writes `job_mark` rows (DC 5.1).
enum JobMarkStatement: StoreStatement {
    /// Inserts a mark, keeping the more urgent priority of an existing one.
    case upsert

    /// Job, item, priority.
    typealias Bindings = Parameters<String, [UInt8], Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO job_mark (job, item, priority) VALUES (?, ?, ?)
        ON CONFLICT (job, item) DO UPDATE SET priority = min(priority, excluded.priority)
        """
    }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Deletes one `job_mark` row.
enum JobMarkDeleteStatement: StoreStatement {
    /// By job and item.
    case delete

    /// Job, item.
    typealias Bindings = Parameters<String, [UInt8]>

    /// The SQL.
    var sql: StaticString { "DELETE FROM job_mark WHERE job = ? AND item = ?" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Reads the most urgent marks of a job.
enum JobMarkQuery: StoreQuery {
    /// Marks in priority order, limited.
    case next

    /// Job, limit.
    typealias Bindings = Parameters<String, Int64>
    /// One mark.
    typealias Row = JobMark

    /// The SQL.
    var sql: StaticString { "SELECT item, priority FROM job_mark WHERE job = ? ORDER BY priority, item LIMIT ?" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}
