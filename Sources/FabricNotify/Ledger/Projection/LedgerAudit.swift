internal import FabricCore
internal import FabricStore
internal import FabricSync

/// The projection audit of the ledger (PN 1.7.11, backbone 2.3): the decision journal is primary and kept as
/// recorded, so the audit checks what can be checked from primary data, that every event placed in a room's main
/// sequence at or above its horizon, not sent by the user and placed within the retention window, has exactly one
/// candidate row. A missing candidate is therefore detectable (attack R1-IC-01), and `rebuild` inserts it as a
/// fetched placement would have decided it.
enum LedgerAudit {
    /// The job name of a rebuild's transaction (the audit's repair runs it under `projectionAudit`).
    static let rebuildJob = JobName("notify.rebuild")
    /// Commits within which terminal candidates are kept (PN 1.7.1 retention); placements older than this need no
    /// row.
    static let retainedCommits: Int64 = 10_000

    /// The digest of the events the journal must hold for the scope's room.
    static func expected<Store: UnreadReading & ~Copyable>(_ scope: DirtyScope, account: UserId, in store: borrowing Store) throws(StoreFailure)
        -> ProjectionDigest
    {
        digest(of: try expectedEvents(scope, account: account, in: store))
    }

    /// The digest of the candidates the journal holds for the scope's room.
    static func stored<Store: UnreadReading & ~Copyable>(_ scope: DirtyScope, in store: borrowing Store) throws(StoreFailure) -> ProjectionDigest {
        digest(of: try storedEvents(scope, in: store))
    }

    /// The events of the scope's room that must have a candidate, in nid order.
    static func expectedEvents<Store: UnreadReading & ~Copyable>(_ scope: DirtyScope, account: UserId, in store: borrowing Store)
        throws(StoreFailure) -> [Int64]
    {
        guard let covered = try window(scope, in: store), case .interned(let own) = try store.lookup(account) else {
            return []
        }
        return try store.query(AuditPlacedEventsQuery.ofSequence, Parameters(covered.main, covered.horizon, covered.oldestCommit, own))
    }

    /// The timeline candidates of the scope's room within the same window, in subject order.
    static func storedEvents<Store: UnreadReading & ~Copyable>(_ scope: DirtyScope, in store: borrowing Store) throws(StoreFailure) -> [Int64] {
        guard let covered = try window(scope, in: store) else {
            return []
        }
        return try store.query(AuditCandidatesQuery.ofRoom, Parameters(covered.room, covered.horizon, covered.oldestCommit))
    }

    /// The room, its main sequence, horizon and oldest commit the audit covers; `nil` for a scope outside rooms, an
    /// unknown room, a room without a horizon, a forgotten room whose history waits to be deleted or is being deleted,
    /// or a room without a main sequence. The compaction deletes a forgotten room's events and placements chunk by
    /// chunk (DC 16) while the journal keeps the candidates as recorded, so from the forget's recording on the room's
    /// placements no longer say which candidates it must hold; the forget mark, written with the forget and removed
    /// in the transaction that deletes the room's timeline structure, covers every partial state, and the missing
    /// main sequence covers the room afterwards. Neither side of such a room is audited (PN 1.7.11).
    private static func window<Store: UnreadReading & ~Copyable>(_ scope: DirtyScope, in store: borrowing Store) throws(StoreFailure) -> AuditWindow? {
        guard case .inside(let roomId) = scope.room, case .interned(let room) = try store.lookup(roomId),
            try !ForgottenRooms.isScheduled(roomId, in: store),
            let horizon = try store.query(AuditHorizonQuery.ofRoom, room).first,
            let main = try store.query(LedgerMainSequenceQuery.ofRoom, room).first?.sequence
        else {
            return nil
        }
        let newest = try store.query(AuditCommitQuery.current, NoBindings()).first ?? 0
        return AuditWindow(room: room, main: main, horizon: horizon, oldestCommit: newest &- retainedCommits)
    }

    /// The digest of a sorted list of event nids.
    private static func digest(of events: [Int64]) -> ProjectionDigest {
        var digester = ProjectionDigester()
        for event in events {
            digester.add(event)
        }
        return digester.finish()
    }
}

/// The ledger's rebuild of one room.
extension LedgerPass {
    /// Inserts the candidates the journal is missing as a fetched placement would have decided them (a missed
    /// notification surfaces quietly under the fetched rules, never with a sound), then applies the room's
    /// reductions (PN 1.7.11 "Derived state").
    mutating func rebuild(room roomId: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .interned(let room) = try txn.lookup(roomId), let meta = try TimelineReads.meta(of: room, in: txn) else {
            try finish(in: &txn)
            return
        }
        let expected = Set(try LedgerAudit.expectedEvents(.room(roomId), account: configuration.account, in: txn))
        let stored = Set(try LedgerAudit.storedEvents(.room(roomId), in: txn))
        var reduction = RoomReduction(room: room, roomId: roomId, account: configuration.account, membership: meta.membership)
        for value in expected.subtracting(stored).sorted() {
            guard let nid = try? EventNid(value), let event = try EventReads.event(nid, in: txn), let placement = try TimelineReads.placement(of: nid, in: txn),
                case .interned(let id) = try txn.identifier(of: nid)
            else {
                continue
            }
            try intake(PlacedEvent(id: id, event: event, placement: placement), room: room, roomId: roomId, reduction: &reduction, in: &txn)
        }
        try reduce(room: room, roomId: roomId, reduction: &reduction, in: &txn)
        try finishCatchUp(in: &txn)
        try finish(in: &txn)
    }
}

/// The scope an audit covers.
private struct AuditWindow {
    /// The room.
    let room: RoomNid
    /// The room's main sequence, whose placements need candidates.
    let main: SequenceID
    /// The inclusive horizon.
    let horizon: [UInt8]
    /// Placements at or before this commit are outside the retention window.
    let oldestCommit: Int64
}

/// Reads a room's horizon key for the audit.
enum AuditHorizonQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The key.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT horizon_key FROM notify_horizon WHERE room_nid = ?1" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Reads the newest commit.
enum AuditCommitQuery: StoreQuery {
    /// The current counter.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// The commit.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT commit_seq FROM store_meta WHERE id = 1" }
    /// `notify`, reading FabricStore's counter.
    var module: SchemaModuleID { .notify }
}

/// Reads the events placed in a main sequence at or above a horizon, within the window, not sent by the user.
enum AuditPlacedEventsQuery: StoreQuery {
    /// One sequence.
    case ofSequence

    /// Sequence, horizon, oldest commit, own user.
    typealias Bindings = Parameters<SequenceID, [UInt8], Int64, UserNid>
    /// The event nid.
    typealias Row = Int64

    /// The SQL; walks one room's main sequence by primary key (the audit runs off the writer, app only).
    var sql: StaticString {
        """
        SELECT ti.event_nid FROM timeline_item AS ti JOIN event AS e ON e.event_nid = ti.event_nid
        WHERE ti.sequence_id = ?1 AND ti.kind = 1 AND ti.order_key >= ?2 AND ti.inserted_commit > ?3 AND e.sender_nid <> ?4
        ORDER BY ti.event_nid
        """
    }
    /// `notify`, reading DC's tables.
    var module: SchemaModuleID { .notify }
}

/// Reads a room's timeline candidates within the window.
enum AuditCandidatesQuery: StoreQuery {
    /// One room.
    case ofRoom

    /// Room, horizon, oldest commit.
    typealias Bindings = Parameters<RoomNid, [UInt8], Int64>
    /// The subject.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT subject_nid FROM notify_candidate WHERE room_nid = ?1 AND source = 1 AND stream_order >= ?2 AND arrival_commit > ?3
        ORDER BY subject_nid
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}
