package import FabricCore
package import FabricStore
internal import FabricWork

/// The local deletion of a forgotten room's history (DC 16 "Forgotten rooms"): the room's events, timeline, search and
/// relation rows, deleted by the compaction job in chunks so no transaction outgrows the 50 ms budget of job chunks.
///
/// The room's state stays (its state and member tables name their events, and the room may be joined again); so do
/// its summary and receipts, which the room's next membership change rewrites. A room joined again before its
/// deletion finished keeps what is left. The work is a `job_mark` of the compaction job keyed by the room ID, written
/// in the transaction that records the server's forget (`sync.membership` with `forget`), so it survives a restart and
/// is the one compaction input that is a mark rather than a scan.
///
/// ```swift
/// try ForgottenRooms.schedule(room, in: &txn)
/// ```
package enum ForgottenRooms {
    /// Records that `room`'s history is to be deleted.
    package static func schedule(_ room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        try JobMarks.add(job: CompactionJob.name, item: Array(room.rawValue.utf8), priority: MarkPriority(0), in: &txn)
    }

    /// Whether a forgotten room waits in a snapshot.
    static func waiting(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        !(try JobMarks.next(job: CompactionJob.name, limit: 1, in: snapshot)).isEmpty
    }

    /// Deletes one chunk of the first waiting room; `finished` when no room waits.
    static func deleteChunk(
        rows: Int, participants: [any EvictionParticipant], in txn: inout WriteTransaction
    ) throws(StoreFailure) -> ChunkWork {
        guard let mark = try JobMarks.next(job: CompactionJob.name, limit: 1, in: txn).first else {
            return .finished
        }
        guard let text = String(validating: mark.item, as: UTF8.self), let room = try? RoomId(text),
            case .interned(let roomNid) = try txn.lookup(room),
            let membership = try txn.query(ForgottenMembershipQuery.ofRoom, roomNid).first,
            membership == OwnMembership.left.rawValue || membership == OwnMembership.banned.rawValue
        else {
            try JobMarks.remove(job: CompactionJob.name, item: mark.item, in: &txn)
            return .worked(1)
        }
        let events = try txn.query(ForgottenEventsQuery.next, Parameters(roomNid, Int64(rows)))
        if !events.isEmpty {
            let purge = EventPurge(room: room, roomNid: roomNid, cause: .forgottenRoom, participants: participants)
            let report = try purge.delete(events, in: &txn)
            return .worked(max(report.deleted.count + report.pinned.count, 1))
        }
        let items = try txn.query(ForgottenItemsQuery.next, Parameters(roomNid, Int64(rows)))
        if !items.isEmpty {
            let mark: StatementEffect = .changes([.timeline: [.room(room)]])
            for item in items {
                try txn.execute(ForgottenItemDelete.item, Parameters(item.sequence, item.key), effect: mark)
            }
            return .worked(items.count)
        }
        for statement in ForgottenStructureDelete.allCases {
            try txn.execute(statement, roomNid, effect: .changes([.timeline: [.room(room)]]))
        }
        try JobMarks.remove(job: CompactionJob.name, item: mark.item, in: &txn)
        return .worked(1)
    }
}

/// What one chunk of a compaction phase did.
enum ChunkWork: Sendable, Equatable {
    /// It changed this many rows (at least one); the phase may have more.
    case worked(Int)
    /// It changed nothing but examined part of what the phase covers; the next chunk goes on from there.
    case scanned
    /// The phase has nothing (more) to do in this run.
    case finished
}

/// One timeline item of a forgotten room.
struct ForgottenItem: Sendable, SQLRowDecodable {
    /// Its sequence.
    let sequence: SequenceID
    /// Its key.
    let key: OrderKey

    /// Decodes `sequence_id, order_key`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        sequence = try row.sequenceID(0)
        key = try row.orderKey(1)
    }
}

/// Reads a room's own membership.
enum ForgottenMembershipQuery: StoreQuery {
    /// One room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The `OwnMembership` code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT own_membership FROM room_meta WHERE room_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Reads a forgotten room's next non-state events, through `event_room_type`.
enum ForgottenEventsQuery: StoreQuery {
    /// At most a count.
    case next

    /// The room and the count.
    typealias Bindings = Parameters<RoomNid, Int64>
    /// An event.
    typealias Row = EventNid

    /// The SQL.
    var sql: StaticString { "SELECT event_nid FROM event WHERE room_nid = ?1 AND state_key IS NULL LIMIT ?2" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Reads a forgotten room's next timeline items.
enum ForgottenItemsQuery: StoreQuery {
    /// At most a count.
    case next

    /// The room and the count.
    typealias Bindings = Parameters<RoomNid, Int64>
    /// An item.
    typealias Row = ForgottenItem

    /// The SQL.
    var sql: StaticString {
        """
        SELECT i.sequence_id, i.order_key FROM timeline_sequence AS s JOIN timeline_item AS i ON i.sequence_id = s.sequence_id
        WHERE s.room_nid = ?1 LIMIT ?2
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Deletes one timeline item of a forgotten room.
enum ForgottenItemDelete: StoreStatement {
    /// By sequence and key.
    case item

    /// The sequence and the key.
    typealias Bindings = Parameters<SequenceID, OrderKey>

    /// The SQL.
    var sql: StaticString { "DELETE FROM timeline_item WHERE sequence_id = ?1 AND order_key = ?2" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The deletions of a forgotten room's timeline structure once its items are gone, in order.
enum ForgottenStructureDelete: StoreStatement, CaseIterable {
    /// The room's gap rows.
    case gaps
    /// The room's page boundaries.
    case boundaries
    /// The room's sequences.
    case sequences

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .gaps: "DELETE FROM timeline_gap WHERE sequence_id IN (SELECT sequence_id FROM timeline_sequence WHERE room_nid = ?1)"
        case .boundaries:
            "DELETE FROM timeline_page_boundary WHERE sequence_id IN (SELECT sequence_id FROM timeline_sequence WHERE room_nid = ?1)"
        case .sequences: "DELETE FROM timeline_sequence WHERE room_nid = ?1"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
