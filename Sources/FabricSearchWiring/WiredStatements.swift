internal import FabricCore
internal import FabricSearch
internal import FabricStore

/// Already applied outbox rows can remain until checkpointed. Read the applied commit and the queue together.
enum WiredOutboxPendingQuery: StoreQuery {
    case any

    typealias Bindings = String
    typealias Row = Int64

    var module: SchemaModuleID { .search }

    var sql: StaticString {
        """
        SELECT 1 FROM search_outbox
        WHERE written_commit > COALESCE((SELECT value FROM search.search_meta WHERE key = ?1), 0)
        LIMIT 1
        """
    }
}

/// Every row of the attached search file's `move_conversation` (version 2), read by the gate in a store snapshot with
/// the file attached as `search`: one row per conversation of the move's starting set.
enum WiredMoveRowsQuery: StoreQuery {
    /// All of them.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// A row.
    typealias Row = WiredMoveRow

    /// The SQL; one row per conversation the account had when the move began, a small table.
    var sql: StaticString { "SELECT room_id, below_event, to_move, moved, done FROM search.move_conversation" }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
}

/// The documents of the attached search file (`search_record`), read in the same snapshot as the move's rows: what a
/// search reads now, for the share "Still preparing search" states.
enum WiredRecordCountQuery: StoreQuery {
    /// All of them.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM search.search_record" }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
}

/// One `move_conversation` row as the gate reads it.
struct WiredMoveRow: SQLRowDecodable, Sendable {
    /// The conversation.
    let room: RoomId
    /// The row as the seam's move reads it.
    let progress: SearchMoveProgress

    /// Decodes `room_id, below_event, to_move, moved, done`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        do {
            room = try RoomId(try row.text(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
        let below: EventNid?
        if let raw = try row.optionalInt64(1) {
            do {
                below = try EventNid(raw)
            } catch {
                throw row.failure(1, .outOfRange)
            }
        } else {
            below = nil
        }
        progress = SearchMoveProgress(
            below: below, done: try row.int64(4) > 0, toMove: Int(try row.int64(2)), moved: Int(try row.int64(3)))
    }
}
