internal import FabricCore
internal import FabricStore

/// One gap as a page request sees it before it is sent (DC 7.4): its row, the room and sequence role it lies
/// in, and the room's work generation.
///
/// Everything a page commit later checks is captured here (backbone 6.3): the commit is applied only when the
/// room's `room_epoch` is unchanged and the gap row still exists with the same tokens; otherwise the page is
/// stale and nothing is written.
struct GapTarget: Sendable, Equatable {
    /// The gap's row.
    let record: GapRecord
    /// The room it belongs to.
    let room: RoomId
    /// Whether it lies in main or in an island.
    let role: SequenceRole
    /// The room's `room_epoch` when the target was read.
    let roomEpoch: RoomEpoch

    /// The gap.
    var gap: GapID { record.id }

    /// The request a page into this gap sends: backward from the newer side when the gap has a backward token,
    /// bounded by the forward token; otherwise forward from the older side (an island's newer edge, DC 7.5),
    /// unbounded because nothing newer is known.
    var plan: PagePlan {
        switch (record.tokens.backward, record.tokens.forward) {
        case (.some(let backward), let forward):
            PagePlan(target: self, direction: .backward, from: backward, to: forward)
        case (.none, .some(let forward)):
            PagePlan(target: self, direction: .forward, from: forward, to: nil)
        case (.none, .none):
            PagePlan(target: self, direction: .backward, from: nil, to: nil)
        }
    }
}

extension GapTarget {
    /// The request a page into this gap sends when it is paged in `direction` where it can be: forward from the older
    /// side, bounded by the backward token, when `direction` is forward and the gap has a forward token; otherwise
    /// `plan`.
    func plan(preferring direction: PaginationDirection) -> PagePlan {
        switch (direction, record.tokens.forward) {
        case (.forward, .some(let forward)): PagePlan(target: self, direction: .forward, from: forward, to: record.tokens.backward)
        case (.forward, .none), (.backward, _): plan
        }
    }
}

/// What one page request sends, and what its commit checks.
struct PagePlan: Sendable, Equatable {
    /// The gap and the facts captured with it.
    let target: GapTarget
    /// `dir`.
    let direction: PaginationDirection
    /// `from`; absent only for a gap row without tokens, which the table's `CHECK` forbids.
    let from: PaginationToken?
    /// `to`, the gap's other side.
    let to: PaginationToken?

    /// Whether the request carries `to`.
    var bound: PaginationBound {
        to == nil ? .unbounded : .toBounded
    }
}

/// Reading and writing the gap rows pagination works on (DC 3.3 `timeline_gap`, 7.4).
enum GapTargets {
    /// The gap as a snapshot shows it, or `nil` when the gap no longer exists (closed or coalesced away).
    static func read<T: RoomStateQuerying & ~Copyable>(_ gap: GapID, in store: borrowing T) throws(StoreFailure) -> GapTarget? {
        guard let row = try store.query(GapTargetQuery.byID, gap).first else {
            return nil
        }
        guard case .interned(let room) = try identifier(of: row.roomNid, in: store) else {
            throw TimelineSlots.invariant("gap of a room that is not interned")
        }
        guard case .known(let meta) = try RoomMetaStore.presence(of: row.roomNid, in: store) else {
            throw TimelineSlots.invariant("gap of a room without room_meta")
        }
        return GapTarget(record: row.record, room: room, role: row.role, roomEpoch: meta.roomEpoch)
    }

    /// The newest gap of the room's main sequence, or `nil` when main has none.
    static func newestInMain<T: RoomStateQuerying & ~Copyable>(of room: RoomId, in store: borrowing T) throws(StoreFailure) -> GapTarget? {
        try edgeGap(of: room, query: .newestInMain, in: store)
    }

    /// The oldest gap of the room's main sequence, or `nil` when main has none.
    static func oldestInMain<T: RoomStateQuerying & ~Copyable>(of room: RoomId, in store: borrowing T) throws(StoreFailure) -> GapTarget? {
        try edgeGap(of: room, query: .oldestInMain, in: store)
    }

    /// Records one failed or non-progressing fill: `retrying` with the failure's name and one more attempt,
    /// or `unavailable` once `limit` attempts are reached.
    static func recordFailure(
        _ gap: GapID, room: RoomId, failure: GapFailureName, limit: GapAttemptLimit, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> GapFillState {
        guard let record = try txn.query(GapRowQuery.byID, gap).first else {
            return .unavailable
        }
        let attempts = record.attempts.addingReportingOverflow(1)
        let next: GapFillState =
            switch limit {
            case .after(let count) where attempts.overflow || attempts.partialValue >= count.value: .unavailable
            case .after, .never: .retrying(failure: failure.rawValue)
            }
        try write(next, attempts: attempts.overflow ? record.attempts : attempts.partialValue, of: gap, room: room, in: &txn)
        return next
    }

    /// Makes the gap `unavailable` at once ("history unavailable here", DC 7.4).
    static func markUnavailable(_ gap: GapID, room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard let record = try txn.query(GapRowQuery.byID, gap).first else {
            return
        }
        try write(.unavailable, attempts: record.attempts, of: gap, room: room, in: &txn)
    }

    /// A page made progress: the gap is `idle` again with no failed attempts.
    static func markProgress(_ gap: GapID, room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard let record = try txn.query(GapRowQuery.byID, gap).first, record.fill != .idle || record.attempts != 0 else {
            return
        }
        try write(.idle, attempts: 0, of: gap, room: room, in: &txn)
    }

    /// The user's retry of an unavailable gap: `idle` with no attempts (DC 7.4 "user retry resets").
    static func reset(_ gap: GapID, room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        try write(.idle, attempts: 0, of: gap, room: room, in: &txn)
    }

    /// Writes a gap's fill columns, marking `timeline` at the room so views and PN's ledger see the state.
    private static func write(_ fill: GapFillState, attempts: Int64, of gap: GapID, room: RoomId, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try txn.execute(
            GapFillUpdate.byID, Parameters(gap, fill.code, attempts, fill.failure), effect: .changes([.timeline: [.room(room)]]))
    }

    /// The gap a main-sequence query finds.
    private static func edgeGap<T: RoomStateQuerying & ~Copyable>(of room: RoomId, query: GapEdgeQuery, in store: borrowing T)
        throws(StoreFailure) -> GapTarget?
    {
        guard case .interned(let roomNid) = try store.lookup(room), let raw = try store.query(query, roomNid).first else {
            return nil
        }
        let gap: GapID
        do {
            gap = try GapID(raw)
        } catch {
            throw .corruptRow(RowLocation(module: .sync, column: "timeline_item.gap_id", defect: .outOfRange))
        }
        return try read(gap, in: store)
    }

    /// The room ID behind an interned integer, in a snapshot or a transaction.
    private static func identifier<T: RoomStateQuerying & ~Copyable>(of room: RoomNid, in store: borrowing T)
        throws(StoreFailure) -> InternLookup<RoomId>
    {
        guard let id = try store.query(RoomIDQuery.byNid, room).first else {
            return .notInterned
        }
        do {
            return .interned(try RoomId(id))
        } catch {
            throw .corruptRow(RowLocation(module: .dataCore, column: "room_ref.room_id", defect: .outOfRange))
        }
    }
}

/// Whether failed or non-progressing pages ever make a gap `unavailable`, and after how many.
enum GapAttemptLimit: Sendable, Hashable {
    /// The gap becomes `unavailable` at this many attempts.
    case after(GapAttemptCount)
    /// Attempts never make the gap `unavailable`: transient failures are retried under the retry policy.
    case never

    /// The progress rule of DC 7.4: the third non-progress response.
    static let progressRule = GapAttemptLimit.after(.third)
}

/// A number of attempts that makes a gap `unavailable`: at least one, so a limit of zero attempts (a gap
/// that is unavailable before any page was asked for) cannot be built.
struct GapAttemptCount: Sendable, Hashable {
    /// The number of attempts, at least one.
    let value: Int64

    /// A count of `value`, which every caller in this type passes as a positive constant.
    private init(positive value: Int64) {
        self.value = value
    }

    /// Three attempts, DC 7.4's progress rule.
    static let third = GapAttemptCount(positive: 3)
}

/// The text a `retrying` gap records in `last_failure`: a `FailureClass` case name, or `noProgress`.
struct GapFailureName: Sendable, Hashable {
    /// The stored text.
    let rawValue: String

    /// A page that moved nothing (DC 7.4 "Progress required").
    static let noProgress = GapFailureName(rawValue: "noProgress")

    /// The name of a classified failure.
    init(_ failure: FailureClass) {
        rawValue = failure.name.rawValue
    }

    /// A fixed name.
    private init(rawValue: String) {
        self.rawValue = rawValue
    }
}

/// One gap row with its room and sequence role.
private struct GapTargetRow: Sendable, SQLRowDecodable {
    /// The gap row.
    let record: GapRecord
    /// The room.
    let roomNid: RoomNid
    /// Main or island.
    let role: SequenceRole

    /// Decodes the nine gap columns, then `room_nid, role`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        record = try GapRecord(row: row)
        do {
            roomNid = try RoomNid(try row.int64(9))
        } catch {
            throw row.failure(9, .outOfRange)
        }
        role = try row.code(SequenceRole.self, 10)
    }
}

/// Reads a gap with its room and role.
private enum GapTargetQuery: StoreQuery {
    /// By gap ID.
    case byID

    /// The gap.
    typealias Bindings = GapID
    /// The row.
    typealias Row = GapTargetRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT g.gap_id, g.sequence_id, g.backward_token, g.forward_token, g.cause, g.fill, g.attempts, g.last_failure,
               g.created_commit, s.room_nid, s.role
        FROM timeline_gap g JOIN timeline_sequence s ON s.sequence_id = g.sequence_id
        WHERE g.gap_id = ?1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Once per page.
    var heat: StatementHeat { .hot }
}

/// Finds the newest or oldest gap item of a room's main sequence.
private enum GapEdgeQuery: StoreQuery {
    /// The gap with the greatest key.
    case newestInMain
    /// The gap with the smallest key.
    case oldestInMain

    /// The room.
    typealias Bindings = RoomNid
    /// The gap ID.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .newestInMain:
            """
            SELECT i.gap_id FROM timeline_sequence s JOIN timeline_item i ON i.sequence_id = s.sequence_id
            WHERE s.room_nid = ?1 AND s.role = 1 AND i.kind = 2 ORDER BY i.order_key DESC LIMIT 1
            """
        case .oldestInMain:
            """
            SELECT i.gap_id FROM timeline_sequence s JOIN timeline_item i ON i.sequence_id = s.sequence_id
            WHERE s.room_nid = ?1 AND s.role = 1 AND i.kind = 2 ORDER BY i.order_key ASC LIMIT 1
            """
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The room ID of an interned room.
private enum RoomIDQuery: StoreQuery {
    /// By integer.
    case byNid

    /// The room.
    typealias Bindings = RoomNid
    /// The ID text.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT room_id FROM room_ref WHERE room_nid = ?1" }
    /// `datacore`.
    var module: SchemaModuleID { .dataCore }
    /// Once per page.
    var heat: StatementHeat { .hot }
}

/// Writes a gap's fill state.
private enum GapFillUpdate: StoreStatement {
    /// By gap ID.
    case byID

    /// Gap, fill, attempts, last failure.
    typealias Bindings = Parameters<GapID, GapFill, Int64, String?>

    /// The SQL.
    var sql: StaticString { "UPDATE timeline_gap SET fill = ?2, attempts = ?3, last_failure = ?4 WHERE gap_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Once per page.
    var heat: StatementHeat { .hot }
}
