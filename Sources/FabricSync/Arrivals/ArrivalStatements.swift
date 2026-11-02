internal import FabricCore
internal import FabricStore

/// Starts an epoch when none exists, its oldest sequence the one the next row takes (agent access 8.2).
enum ArrivalEpochStart: StoreStatement {
    /// The one row.
    case ifAbsent

    /// The new epoch's bytes.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO access_arrival_epoch (id, epoch, oldest_seq)
        VALUES (1, ?1, (SELECT COALESCE(MAX(seq), 0) + 1 FROM access_arrival))
        ON CONFLICT (id) DO NOTHING
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Appends one row in this commit.
enum ArrivalInsert: StoreStatement {
    /// The row.
    case row

    /// Source, type, room, event, sender, state key, settled row, flags, arrival time.
    typealias Bindings = Parameters<ArrivalSource, String, Int64?, Int64?, Int64?, String?, Int64?, Int64, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO access_arrival
          (source, type, room_nid, event_nid, sender_nid, state_key, settles_seq, flags, arrived_ms, commit_seq)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Clears `highlight_pending` (bit 5) on every row of an event and sets `mentions_me` (bit 0) as decided.
enum ArrivalMentionSettle: StoreStatement {
    /// The event's rows.
    case ofEvent

    /// The decided `mentions_me` bit and the event.
    typealias Bindings = Parameters<Int64, EventNid>

    /// The SQL.
    var sql: StaticString { "UPDATE access_arrival SET flags = (flags & ~(32 | 1)) | ?1 WHERE event_nid = ?2 AND (flags & 32) != 0" }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The bounds' deletions.
enum ArrivalPrune: StoreStatement {
    /// Rows whose sequence is at most the parameter.
    case upToSeq
    /// Rows older than the newest by more than the parameter, in milliseconds.
    case olderThan

    /// The bound.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .upToSeq: "DELETE FROM access_arrival WHERE seq <= ?1"
        case .olderThan: "DELETE FROM access_arrival WHERE arrived_ms < (SELECT arrived_ms FROM access_arrival ORDER BY seq DESC LIMIT 1) - ?1"
        }
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Moves the epoch's oldest sequence, or deletes the journal.
enum ArrivalReset: StoreStatement {
    /// Moves the epoch's oldest sequence to the oldest row kept.
    case moveOldest
    /// Deletes every row.
    case deleteRows
    /// Deletes the epoch.
    case deleteEpoch

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .moveOldest: "UPDATE access_arrival_epoch SET oldest_seq = COALESCE((SELECT MIN(seq) FROM access_arrival), oldest_seq) WHERE id = 1"
        case .deleteRows: "DELETE FROM access_arrival"
        case .deleteEpoch: "DELETE FROM access_arrival_epoch"
        }
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The journal's reads inside the writing transaction.
enum ArrivalQuery {
    /// The epoch row, when one exists.
    static let epoch = ArrivalEpochQuery.current
    /// The newest sequence.
    static let newestSeq = ArrivalScalarQuery.newestSeq
    /// The newest arrival time.
    static let newestArrival = ArrivalScalarQuery.newestArrival
    /// An event's row still waiting for its decryption, with no settle row of the event.
    static let awaitingSettle = ArrivalPendingQuery.awaitingSettle
}

/// One integer the journal reads.
enum ArrivalScalarQuery: StoreQuery {
    /// The newest sequence.
    case newestSeq
    /// The newest arrival time.
    case newestArrival
    /// The first row whose highlight is undecided.
    case firstPending

    /// No parameters.
    typealias Bindings = NoBindings
    /// The integer.
    typealias Row = Int64

    /// The SQL; an empty journal answers no row.
    var sql: StaticString {
        switch self {
        case .newestSeq: "SELECT seq FROM access_arrival ORDER BY seq DESC LIMIT 1"
        case .newestArrival: "SELECT arrived_ms FROM access_arrival ORDER BY seq DESC LIMIT 1"
        case .firstPending: "SELECT seq FROM access_arrival WHERE (flags & 32) != 0 ORDER BY seq LIMIT 1"
        }
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Whether an event has a row.
enum ArrivalEventQuery: StoreQuery {
    /// Any row of the event.
    case anyRow

    /// The event.
    typealias Bindings = EventNid
    /// A constant.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT 1 FROM access_arrival WHERE event_nid = ?1 LIMIT 1" }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The epoch row.
enum ArrivalEpochQuery: StoreQuery {
    /// The one row.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// The epoch and the oldest sequence.
    typealias Row = ArrivalEpochRow

    /// The SQL.
    var sql: StaticString { "SELECT epoch, oldest_seq FROM access_arrival_epoch WHERE id = 1" }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The epoch and the oldest sequence kept.
struct ArrivalEpochRow: Sendable, SQLRowDecodable {
    /// The epoch.
    let epoch: ArrivalEpoch
    /// The oldest sequence.
    let oldest: Int64

    /// Decodes `epoch, oldest_seq`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        epoch = ArrivalEpoch(bytes: try row.blob(0))
        oldest = try row.int64(1)
    }
}

/// An event's pending row.
enum ArrivalPendingQuery: StoreQuery {
    /// The row of an event flagged `decryption_pending` with no settle row of the event.
    case awaitingSettle

    /// The event.
    typealias Bindings = EventNid
    /// The row.
    typealias Row = ArrivalPendingRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT seq, type, room_nid, sender_nid, state_key, flags FROM access_arrival AS a
        WHERE a.event_nid = ?1 AND a.source IN (1, 2) AND (a.flags & 16) != 0
          AND NOT EXISTS (SELECT 1 FROM access_arrival AS s WHERE s.event_nid = ?1 AND s.source = 3)
        ORDER BY seq LIMIT 1
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A row a settle row points at.
struct ArrivalPendingRow: Sendable, SQLRowDecodable {
    /// Its sequence.
    let seq: Int64
    /// Its type.
    let type: String
    /// Its room.
    let room: RoomNid?
    /// Its sender.
    let sender: UserNid?
    /// Its state key.
    let stateKey: String?
    /// Its flags.
    let flags: ArrivalFlags

    /// Decodes `seq, type, room_nid, sender_nid, state_key, flags`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        seq = try row.int64(0)
        type = try row.text(1)
        do {
            room = try row.optionalInt64(2).map { value throws(InternedIDError) in try RoomNid(value) }
            sender = try row.optionalInt64(3).map { value throws(InternedIDError) in try UserNid(value) }
        } catch {
            throw row.failure(2, .outOfRange)
        }
        stateKey = try row.optionalText(4)
        flags = ArrivalFlags(rawValue: try row.int64(5))
    }
}
