package import FabricCore
package import FabricStore

/// `bootstrap_plan` and `room_meta.bootstrap` (DC 3.4, 6.5): which joined rooms still need a bootstrap chunk,
/// in the skeleton's activity order.
///
/// The skeleton's units plan every joined room they apply, priority = the room's rank in the skeleton's activity
/// order; the bootstrap job takes the next pending rooms by priority, marks them in flight while their chunk is
/// applied and done in each room's final part. A kill, an acquisition or a missing spill file re-runs a chunk from
/// `pending`: rows in flight return to pending when the job starts, and re-applied parts are upserts.
///
/// ```swift
/// try BootstrapPlanStore.plan(room, priority: rank, in: &txn)       // skeleton unit
/// try BootstrapPlanStore.markDone(room, in: &txn)                   // a chunk's final part of the room
/// ```
package enum BootstrapPlanStore {
    /// Rooms whose chunk failed this many times are left to the stream and repair: a room that cannot be applied
    /// must never hold the job in a loop. Only failures of the chunk count (`markFailed`), including a request the
    /// server keeps rejecting (`BootstrapAttemptCharge`): a kill, a cancellation, a stop or an acquisition while a
    /// chunk is in flight is a re-run from `pending` (DC 6.5), so it spends no attempt, or a bootstrap interrupted
    /// more often than this limit would leave its rooms at `summaryTypes` coverage (C82).
    package static let attemptLimit: Int64 = 3

    /// Plans `room` at `priority` (lower first): a new row is pending; an existing row returns to pending (a
    /// continuity loss makes every joined room's state stale again, DC 6.8).
    package static func plan(_ room: RoomId, priority: Int64, in txn: inout WriteTransaction) throws(StoreFailure) {
        let nid = try txn.intern(room)
        try txn.execute(PlanWrite.upsertPending, Parameters(nid, priority), effect: .bookkeeping)
        try setBootstrap(.pending, room: room, nid: nid, in: &txn)
    }

    /// Marks `room`'s chunk applied.
    package static func markDone(_ room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .interned(let nid) = try txn.lookup(room) else {
            return
        }
        try txn.execute(PlanStateWrite.done, nid, effect: .bookkeeping)
        try setBootstrap(.done, room: room, nid: nid, in: &txn)
    }

    /// Writes the room's bootstrap state. The state decides whether the room's own receipts count as loaded (DC 11.3:
    /// counts carry `ownReceiptUnknown` while the chunk is pending and no own receipt is stored), so a change marks
    /// `receipts` at the room and the counts count every row again in this transaction: a chunk response that does
    /// not mention a planned room marks it done in a commit with no other mark of it, and the rows kept the flag a
    /// rebuild no longer sets (BB-A9). An unchanged state marks nothing.
    private static func setBootstrap(_ state: RoomBootstrap, room: RoomId, nid: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard try txn.query(RoomBootstrapRead.ofRoom, nid).first != state.rawValue else {
            return
        }
        try txn.execute(RoomBootstrapWrite.set, Parameters(state, nid), effect: .changes([.receipts: [.room(room)]]))
    }

    /// Returns `room` to pending after its chunk failed for a reason of its own (its section could not be
    /// applied, the server answered the chunk request with a failure, or the chunk's response could not be read),
    /// counting the attempt.
    package static func markFailed(_ room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .interned(let nid) = try txn.lookup(room) else {
            return
        }
        try txn.execute(PlanStateWrite.failed, nid, effect: .bookkeeping)
    }

    /// Marks the rooms of a chunk in flight. It counts no attempt: an interrupted chunk returns to pending through
    /// `resetInFlight` uncounted, and a failed one counts through `markFailed`.
    package static func markInFlight(_ rooms: [RoomId], in txn: inout WriteTransaction) throws(StoreFailure) {
        for room in rooms {
            guard case .interned(let nid) = try txn.lookup(room) else {
                continue
            }
            try txn.execute(PlanStateWrite.inFlight, nid, effect: .bookkeeping)
        }
    }

    /// Returns every row in flight to pending: the job starting in a new process cannot read another process's
    /// chunk (acquisition emptied `staging/spill/`).
    package static func resetInFlight(in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(PlanReset.inFlight, NoBindings(), effect: .bookkeeping)
    }

    /// The pending rooms in priority order with their joined-count hints, at most `limit` of them, skipping rooms
    /// whose attempts reached the limit.
    package static func pending(limit: Int, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [PlannedRoom] {
        try snapshot.query(PendingPlanQuery.byPriority, Parameters(attemptLimit, Int64(limit))).compactMap { row in
            (try? RoomId(row.roomId)).map { PlannedRoom(room: $0, joinedCount: row.joinedCount) }
        }
    }

    /// Whether any row is in flight.
    package static func hasInFlight(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        try snapshot.query(InFlightProbe.any, NoBindings()).first != nil
    }
}

/// A pending room with what sizes its chunk.
package struct PlannedRoom: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// The skeleton's `m.joined_member_count` hint, when the server sent one.
    package let joinedCount: Int64?

    /// A planned room from its parts.
    package init(room: RoomId, joinedCount: Int64?) {
        self.room = room
        self.joinedCount = joinedCount
    }
}

/// One pending plan row with its hint.
private struct PendingPlanRow: Sendable, SQLRowDecodable {
    /// The room ID.
    let roomId: String
    /// The joined-count hint.
    let joinedCount: Int64?

    /// Decodes `room_id, joined_count`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        roomId = try row.text(0)
        joinedCount = try row.optionalInt64(1)
    }
}

/// Plans a room.
private enum PlanWrite: StoreStatement {
    /// Inserts or resets a row to pending.
    case upsertPending

    /// Room and priority.
    typealias Bindings = Parameters<RoomNid, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO bootstrap_plan (room_nid, priority, state, attempts) VALUES (?1, ?2, 1, 0)
        ON CONFLICT (room_nid) DO UPDATE SET priority = excluded.priority, state = 1, attempts = 0
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Moves one row between states.
private enum PlanStateWrite: StoreStatement {
    /// Applied.
    case done
    /// Back to pending after a failure.
    case failed
    /// Being fetched.
    case inFlight

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .done: "UPDATE bootstrap_plan SET state = 3 WHERE room_nid = ?1"
        case .failed: "UPDATE bootstrap_plan SET state = 1, attempts = attempts + 1 WHERE room_nid = ?1"
        case .inFlight: "UPDATE bootstrap_plan SET state = 2 WHERE room_nid = ?1"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Returns rows in flight to pending.
private enum PlanReset: StoreStatement {
    /// Every row in flight.
    case inFlight

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "UPDATE bootstrap_plan SET state = 1 WHERE state = 2" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Reads `room_meta.bootstrap`.
private enum RoomBootstrapRead: StoreQuery {
    /// One room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The stored code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT bootstrap FROM room_meta WHERE room_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes `room_meta.bootstrap`.
private enum RoomBootstrapWrite: StoreStatement {
    /// One room.
    case set

    /// The code and the room.
    typealias Bindings = Parameters<RoomBootstrap, RoomNid>

    /// The SQL.
    var sql: StaticString { "UPDATE room_meta SET bootstrap = ?1 WHERE room_nid = ?2" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Reads the next pending rooms.
private enum PendingPlanQuery: StoreQuery {
    /// By priority.
    case byPriority

    /// The attempt limit and the row limit.
    typealias Bindings = Parameters<Int64, Int64>
    /// One row.
    typealias Row = PendingPlanRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.room_id, h.joined_count FROM bootstrap_plan AS p
        JOIN room_ref AS r ON r.room_nid = p.room_nid
        LEFT JOIN server_hint AS h ON h.room_nid = p.room_nid
        WHERE p.state = 1 AND p.attempts < ?1
        ORDER BY p.priority, p.room_nid LIMIT ?2
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Whether a row is in flight.
private enum InFlightProbe: StoreQuery {
    /// Any row.
    case any

    /// No parameters.
    typealias Bindings = NoBindings
    /// A row's room.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT room_nid FROM bootstrap_plan WHERE state = 2 LIMIT 1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
