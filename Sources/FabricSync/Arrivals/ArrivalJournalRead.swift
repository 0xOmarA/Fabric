package import FabricCore
package import FabricStore

/// Reads the arrival journal (agent access 8.2), from any process: the epoch, the rows a cursor has not read, and the
/// settled watermark, past which no reader reads while a highlight is undecided.
///
/// ```swift
/// guard case .open(let epoch) = try ArrivalJournalRead.epoch(in: snapshot) else { return .cursorExpired }
/// let rows = try ArrivalJournalRead.rows(after: cursor, upTo: try ArrivalJournalRead.settledWatermark(in: snapshot), in: snapshot)
/// ```
package enum ArrivalJournalRead {
    /// The journal's epoch and the oldest sequence it keeps, or that it is not written.
    package static func epoch(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ArrivalJournalState {
        guard let row = try snapshot.query(ArrivalEpochQuery.current, NoBindings()).first else {
            return .notWritten
        }
        return .open(row.epoch, oldest: row.oldest)
    }

    /// The newest sequence a reader may read: just before the first row whose highlight is undecided, else the newest
    /// row; zero for an empty journal.
    package static func settledWatermark(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int64 {
        if let pending = try snapshot.query(ArrivalReadScalar.firstPending, NoBindings()).first {
            return pending &- 1
        }
        return try snapshot.query(ArrivalReadScalar.newest, NoBindings()).first ?? 0
    }

    /// The rows after `cursor` up to `watermark`, oldest first, at most `limit`.
    package static func rows(after cursor: Int64, upTo watermark: Int64, limit: Int64, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> [ArrivalRecord]
    {
        try snapshot.query(ArrivalRowsQuery.range, Parameters(cursor, watermark, limit))
    }

    /// How many rows the journal holds.
    package static func count(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int64 {
        try snapshot.query(ArrivalReadScalar.count, NoBindings()).first ?? 0
    }
}

/// Whether the journal is written.
package enum ArrivalJournalState: Sendable, Hashable {
    /// It is, in this epoch, keeping sequences from `oldest`.
    case open(ArrivalEpoch, oldest: Int64)
    /// It is not: the account has no grant.
    case notWritten
}

/// One journal row as a reader sees it.
package struct ArrivalRecord: Sendable, Hashable, SQLRowDecodable {
    /// Its sequence.
    package let seq: Int64
    /// Where it came from; a code a newer build wrote reads as `nil`.
    package let source: ArrivalSource?
    /// Its type.
    package let type: String
    /// Its room.
    package let room: RoomId?
    /// Its event.
    package let event: EventId?
    /// Its sender.
    package let sender: UserId?
    /// Its state key.
    package let stateKey: String?
    /// The row a settle row settles.
    package let settles: Int64?
    /// Its flags.
    package let flags: ArrivalFlags

    /// Decodes `seq, source, type, room_id, event_id, user_id, state_key, settles_seq, flags`; identifiers resolved through
    /// the interning tables, which may have released an integer, so an unresolved one reads as absent.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        seq = try row.int64(0)
        source = ArrivalSource(rawValue: try row.int64(1))
        type = try row.text(2)
        room = try row.optionalText(3).flatMap { try? RoomId($0) }
        event = try row.optionalText(4).flatMap { try? EventId($0) }
        sender = try row.optionalText(5).flatMap { try? UserId($0) }
        stateKey = try row.optionalText(6)
        settles = try row.optionalInt64(7)
        flags = ArrivalFlags(rawValue: try row.int64(8))
    }
}

/// The journal's scalar reads.
private enum ArrivalReadScalar: StoreQuery {
    /// The first row whose highlight is undecided.
    case firstPending
    /// The newest row.
    case newest
    /// The rows.
    case count

    /// No parameters.
    typealias Bindings = NoBindings
    /// The integer.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .firstPending: "SELECT seq FROM access_arrival WHERE (flags & 32) != 0 ORDER BY seq LIMIT 1"
        case .newest: "SELECT seq FROM access_arrival ORDER BY seq DESC LIMIT 1"
        case .count: "SELECT COUNT(*) FROM access_arrival"
        }
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A range of rows.
private enum ArrivalRowsQuery: StoreQuery {
    /// After a cursor, up to a watermark, at most a limit.
    case range

    /// Cursor, watermark, limit.
    typealias Bindings = Parameters<Int64, Int64, Int64>
    /// One row.
    typealias Row = ArrivalRecord

    /// The SQL.
    var sql: StaticString {
        """
        SELECT a.seq, a.source, a.type, r.room_id, e.event_id, u.user_id, a.state_key, a.settles_seq, a.flags
        FROM access_arrival AS a
        LEFT JOIN room_ref AS r ON r.room_nid = a.room_nid
        LEFT JOIN event_ref AS e ON e.event_nid = a.event_nid
        LEFT JOIN user_ref AS u ON u.user_nid = a.sender_nid
        WHERE a.seq > ?1 AND a.seq <= ?2 ORDER BY a.seq LIMIT ?3
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}
