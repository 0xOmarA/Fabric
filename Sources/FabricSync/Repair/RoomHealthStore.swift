package import FabricCore
package import FabricStore

/// A room's health as `room_health` records it (DC 3.4, 6.9): healthy rooms have no row.
///
/// The row is what the room list and header show as "degraded" (`room_summary.health`) and what the
/// automatic repair policy reads; its `repairs` counts the consecutive repairs that ended with the room
/// still degraded, so a second one with the same anomaly stops automatic repair (no repair loop).
///
/// ```swift
/// if case .degraded(let record) = try RoomHealthStore.health(of: room, in: snapshot) { show(record.reason) }
/// ```
package enum RoomHealth: Sendable, Equatable {
    /// No anomaly is recorded.
    case healthy
    /// An anomaly was detected and no repair is running.
    case degraded(RoomHealthRecord)
    /// A repair is running (its `capture` step marked it).
    case repairing(RoomHealthRecord)
}

/// One `room_health` row.
package struct RoomHealthRecord: Sendable, Equatable {
    /// The anomaly.
    package let reason: RoomAnomaly
    /// The commit that detected it.
    package let detected: CommitSeq
    /// Consecutive repairs that ended with the room still degraded.
    package let repairs: Int64
}

/// Reads and writes `room_health`.
package enum RoomHealthStore {
    /// The room's health in a snapshot or transaction.
    package static func health<T: RoomStateQuerying & ~Copyable>(of room: RoomId, in store: borrowing T) throws(StoreFailure)
        -> RoomHealth
    {
        guard case .interned(let nid) = try store.lookup(room), let row = try store.query(HealthRowQuery.byRoom, nid).first else {
            return .healthy
        }
        let record = RoomHealthRecord(reason: row.reason, detected: row.detected, repairs: row.repairs)
        return switch row.state {
        case .degraded: .degraded(record)
        case .repairing: .repairing(record)
        }
    }

    /// Records `reason` as the room's anomaly with `repairs` consecutive unsuccessful repairs.
    static func markDegraded(_ room: RoomId, reason: RoomAnomaly, repairs: Int64, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(
            RoomHealthUpsert.row, Parameters(try txn.intern(room), RoomHealthState.degraded, reason, repairs),
            effect: .changes([.health: [.room(room)]]))
    }

    /// Marks a running repair, keeping the recorded anomaly (or `reason` for a room without a row).
    static func markRepairing(_ room: RoomId, reason: RoomAnomaly, in txn: inout WriteTransaction) throws(StoreFailure) {
        let kept: RoomHealthRecord? =
            switch try health(of: room, in: txn) {
            case .healthy: nil
            case .degraded(let record), .repairing(let record): record
            }
        try txn.execute(
            RoomHealthUpsert.row, Parameters(try txn.intern(room), RoomHealthState.repairing, kept?.reason ?? reason, kept?.repairs ?? 0),
            effect: .changes([.health: [.room(room)]]))
    }

    /// Deletes the room's row: the room is healthy.
    static func clear(_ room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(RoomHealthDelete.byRoom, try txn.intern(room), effect: .changes([.health: [.room(room)]]))
    }
}

/// One stored `room_health` row.
private struct RoomHealthRow: Sendable, SQLRowDecodable {
    /// Degraded or repairing.
    let state: RoomHealthState
    /// The anomaly.
    let reason: RoomAnomaly
    /// The detecting commit.
    let detected: CommitSeq
    /// Consecutive unsuccessful repairs.
    let repairs: Int64

    /// Decodes `state, reason, detected_commit, repairs`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        state = try row.code(RoomHealthState.self, 0)
        reason = try row.code(RoomAnomaly.self, 1)
        do {
            detected = try CommitSeq(try row.int64(2))
        } catch {
            throw row.failure(2, .outOfRange)
        }
        repairs = try row.int64(3)
    }
}

/// Reads a room's health row.
private enum HealthRowQuery: StoreQuery {
    /// By room.
    case byRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The row.
    typealias Row = RoomHealthRow

    /// The SQL.
    var sql: StaticString { "SELECT state, reason, detected_commit, repairs FROM room_health WHERE room_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes a room's health row; the detecting commit is the one being built.
private enum RoomHealthUpsert: StoreStatement {
    /// The upsert.
    case row

    /// Room, state, reason, repairs.
    typealias Bindings = Parameters<RoomNid, RoomHealthState, RoomAnomaly, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO room_health (room_nid, state, reason, detected_commit, repairs)
        VALUES (?1, ?2, ?3, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1), ?4)
        ON CONFLICT (room_nid) DO UPDATE SET
          state = excluded.state, reason = excluded.reason, detected_commit = excluded.detected_commit,
          repairs = excluded.repairs
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Deletes a room's health row.
private enum RoomHealthDelete: StoreStatement {
    /// By room.
    case byRoom

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString { "DELETE FROM room_health WHERE room_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
