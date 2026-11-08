internal import FabricCore
internal import FabricStore

/// `room_parts_coverage`: a room's member coverage from before the first state part of a stream delta applied in
/// parts (DC 6.4 step 5a, 6.7), kept durably so a kill between parts changes nothing.
///
/// The first part marks the member list partial so no encrypted send uses a half-applied list; the room's final
/// part puts the earlier coverage back at its own commit, since a delta's parts prove nothing new about coverage, and
/// a member read planned before it, answered at the position before the delta, plans again (`MemberCapture.admits`).
/// While a row exists no member read is planned for the room (`holds`). When the engine
/// stops after some parts committed, the response is requested again from the same `since` and its first part runs
/// again, by which time `room_meta` holds that first part's `partial`: reading "before" from there would leave a
/// complete room partial for good. So the first part records the coverage only when no row exists, and the
/// response's room application takes the row. Rows are pending state of the stored position, never of a response
/// (backbone 2.2): every write of `sync_position` empties the table, so a row present while a response is applied
/// was left by an earlier, interrupted response from the same position.
///
/// ```swift
/// try PartsCoverageStore.keep(meta.memberCoverage, nid: nid, in: &txn)   // a delta's first state part
/// if let before = try PartsCoverageStore.take(nid: nid, in: &txn) { ... } // the room's final part or whole delta
/// try PartsCoverageStore.clear(in: &txn)                                  // with every sync_position write
/// ```
enum PartsCoverageStore {
    /// Records `coverage` as the room's coverage before its parts, unless an interrupted application of a response
    /// from the same position already recorded the earlier value.
    static func keep(_ coverage: Completeness, nid: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(
            PartsCoverageWrite.keepFirst,
            Parameters(
                MemberCompleteness.code(of: coverage), MemberCompleteness.commit(of: coverage, otherwise: try PendingCommit.read(in: txn)),
                MemberCompleteness.reasonCode(of: coverage), nid),
            effect: .bookkeeping)
    }

    /// Whether a stream delta of the room is being applied in state parts: its first part recorded the coverage from
    /// before them and neither its final part nor a write of `sync_position` has taken the row yet. No whole member list
    /// read is planned meanwhile (`MemberFetchPlan.planned`, `SendGate`, `StatePartsWait`): it would be answered at the
    /// position before the delta, older than the member keys the earlier parts wrote.
    static func holds<T: RoomStateQuerying & ~Copyable>(nid: RoomNid, in txn: borrowing T) throws(StoreFailure) -> Bool {
        try !txn.query(PartsCoverageQuery.ofRoom, nid).isEmpty
    }

    /// Removes and returns the room's recorded coverage, when its parts recorded one.
    static func take(nid: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) -> Completeness? {
        guard let row = try txn.query(PartsCoverageQuery.ofRoom, nid).first else {
            return nil
        }
        try txn.execute(PartsCoverageDelete.ofRoom, nid, effect: .bookkeeping)
        return row.coverage
    }

    /// Empties the table: the stored position changes, so no response from the old one continues.
    static func clear(in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(PartsCoverageClear.all, NoBindings(), effect: .bookkeeping)
    }
}

/// One recorded coverage.
private struct PartsCoverageRow: Sendable, SQLRowDecodable {
    /// The coverage.
    let coverage: Completeness

    /// Decodes `member_coverage, member_coverage_commit, member_partial_reason`; a reason that disagrees with its
    /// code is `corruptRow(.outOfRange)`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        coverage = try MemberCompleteness.decode(row, code: 0, commit: 1, reason: 2)
    }
}

/// Records a room's coverage before its parts.
private enum PartsCoverageWrite: StoreStatement {
    /// Inserts the row; an existing row keeps the value an interrupted application recorded first.
    case keepFirst

    /// Coverage, establishing commit, partial reason code and the room.
    typealias Bindings = Parameters<MemberCoverage, CommitSeq, Int64?, RoomNid>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO room_parts_coverage (member_coverage, member_coverage_commit, member_partial_reason, room_nid) VALUES (?1, ?2, ?3, ?4)
        ON CONFLICT (room_nid) DO NOTHING
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Once per oversized room of a response.
    var heat: StatementHeat { .hot }
}

/// Reads a room's recorded coverage.
private enum PartsCoverageQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The coverage.
    typealias Row = PartsCoverageRow

    /// The SQL.
    var sql: StaticString {
        "SELECT member_coverage, member_coverage_commit, member_partial_reason FROM room_parts_coverage WHERE room_nid = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Once per room of a stream response.
    var heat: StatementHeat { .hot }
}

/// Deletes one room's recorded coverage.
private enum PartsCoverageDelete: StoreStatement {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString { "DELETE FROM room_parts_coverage WHERE room_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Once per oversized room of a response.
    var heat: StatementHeat { .hot }
}

/// Empties the recorded coverage when the stored position changes.
private enum PartsCoverageClear: StoreStatement {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL: the table holds at most the oversized rooms of one response.
    var sql: StaticString { "DELETE FROM room_parts_coverage" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
