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
/// The events go in passes over the room's rows of `event_room_type` (Law 11, DC 17): a chunk reads at most `rows`
/// rows of the room after the place the previous chunk stopped at, state rows included, and deletes the non-state
/// ones among them, so no chunk steps over the room's kept state again and a chunk's cost does not grow with the
/// room's state (a 300,000-member room's chunks cost what a small room's do). Where a pass stands lives in the run's
/// memory (`ForgottenScan`): a pass that deleted something is followed by one more from the start, and the timeline
/// goes only after a whole pass found nothing left, so a chunk whose progress was lost (its commit failed, the run
/// restarted) or an event stored behind the pass while it ran is still deleted. Between the last pass and the timeline,
/// the participants delete their rows of the room that name no event (PN's history records), at most `rows` a chunk,
/// so the room stays waiting until they are gone and no chunk outgrows its bound.
///
/// ```swift
/// try ForgottenRooms.schedule(room, in: &txn)
/// ```
package enum ForgottenRooms {
    /// Records that `room`'s history is to be deleted.
    package static func schedule(_ room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        try JobMarks.add(job: CompactionJob.name, item: Array(room.rawValue.utf8), priority: MarkPriority(0), in: &txn)
    }

    /// Whether `room`'s history waits to be deleted or is being deleted: its mark is stored from the transaction that
    /// records the forget until the chunk that deletes the room's timeline structure (or finds the room joined again)
    /// removes it in its own transaction. Between the two, a reader sees any partial state of the deletion, so a check
    /// that compares the room's placements with rows kept apart from them (the notification ledger's audit, PN 1.7.11)
    /// asks this instead of guessing from what is left.
    package static func isScheduled<Store: RoomStateQuerying & ~Copyable>(_ room: RoomId, in store: borrowing Store) throws(StoreFailure)
        -> Bool
    {
        !(try store.query(ForgottenMarkQuery.ofRoom, Parameters(CompactionJob.name.rawValue, Array(room.rawValue.utf8)))).isEmpty
    }

    /// Whether a forgotten room waits in a snapshot.
    static func waiting(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        !(try JobMarks.next(job: CompactionJob.name, limit: 1, in: snapshot)).isEmpty
    }

    /// Deletes one chunk of the first waiting room; `finished` when no room waits. `scan` is where the run's deletion
    /// of that room stands, kept by the job between chunks.
    static func deleteChunk(
        rows: Int, participants: [any EvictionParticipant], scan: inout ForgottenScan?, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> ChunkWork {
        guard let mark = try JobMarks.next(job: CompactionJob.name, limit: 1, in: txn).first else {
            scan = nil
            return .finished
        }
        guard let text = String(validating: mark.item, as: UTF8.self), let room = try? RoomId(text),
            case .interned(let roomNid) = try txn.lookup(room),
            let membership = try txn.query(ForgottenMembershipQuery.ofRoom, roomNid).first,
            membership == OwnMembership.left.rawValue || membership == OwnMembership.banned.rawValue
        else {
            try JobMarks.remove(job: CompactionJob.name, item: mark.item, in: &txn)
            scan = nil
            return .worked(1)
        }
        let stage = scan.flatMap { $0.room == roomNid ? $0.stage : nil } ?? .events(from: .beginning, pass: .deletedNone)
        switch stage {
        case .events(let from, let pass):
            let step = try deleteEvents(of: room, roomNid, from: from, pass: pass, rows: rows, participants: participants, in: &txn)
            scan = ForgottenScan(room: roomNid, stage: step.next)
            return step.work
        case .participantRows:
            let deleted = try deleteParticipantRows(
                ForgottenRoomChunk(room: room, roomNid: roomNid, limit: rows), participants: participants, in: &txn)
            guard deleted == 0 else {
                scan = ForgottenScan(room: roomNid, stage: .participantRows)
                return .worked(deleted)
            }
            return try timelineChunk(of: room, roomNid, mark: mark.item, rows: rows, scan: &scan, in: &txn)
        case .timeline:
            return try timelineChunk(of: room, roomNid, mark: mark.item, rows: rows, scan: &scan, in: &txn)
        }
    }

    /// Deletes the room's next timeline items, or its structure and its mark once none is left.
    private static func timelineChunk(
        of room: RoomId, _ roomNid: RoomNid, mark: [UInt8], rows: Int, scan: inout ForgottenScan?, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> ChunkWork {
        let work = try deleteTimeline(of: room, roomNid, rows: rows, in: &txn)
        guard case .finished = work else {
            scan = ForgottenScan(room: roomNid, stage: .timeline)
            return work
        }
        try JobMarks.remove(job: CompactionJob.name, item: mark, in: &txn)
        scan = nil
        return .worked(1)
    }

    /// Asks the participants in turn to delete their rows of the room that name no event, the chunk's bound shared
    /// among them; returns how many they deleted.
    private static func deleteParticipantRows(
        _ chunk: ForgottenRoomChunk, participants: [any EvictionParticipant], in txn: inout WriteTransaction
    ) throws(StoreFailure) -> Int {
        var deleted = 0
        for participant in participants {
            let left = chunk.limit &- deleted
            guard left > 0 else {
                break
            }
            let share = ForgottenRoomChunk(room: chunk.room, roomNid: chunk.roomNid, limit: left)
            deleted &+= min(max(try participant.forgottenRoomRowsDeleted(share, in: &txn), 0), left)
        }
        return deleted
    }

    /// Reads the room's next `rows` events from `from` and deletes the non-state ones among them.
    private static func deleteEvents(
        of room: RoomId, _ roomNid: RoomNid, from: ForgottenScanStart, pass: ForgottenPass, rows: Int, participants: [any EvictionParticipant],
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> ForgottenStep {
        let read: [ForgottenScanRow]
        switch from {
        case .beginning:
            read = try txn.query(ForgottenEventsQuery.fromStart, Parameters(roomNid, Int64(rows)))
        case .after(let position):
            read = try txn.query(ForgottenEventsAfterQuery.after, Parameters(roomNid, position.type, position.event, Int64(rows)))
        }
        let doomed = read.filter { $0.category == .message }.map(\.event)
        var work = ChunkWork.scanned
        var passResult = pass
        if !doomed.isEmpty {
            let purge = EventPurge(room: room, roomNid: roomNid, cause: .forgottenRoom, participants: participants)
            let report = try purge.delete(doomed, in: &txn)
            work = .worked(max(report.deleted.count + report.pinned.count, 1))
            passResult = .deletedSome
        }
        guard read.count >= rows, let last = read.last else {
            let next: ForgottenStage = passResult == .deletedSome ? .events(from: .beginning, pass: .deletedNone) : .participantRows
            return ForgottenStep(work: work, next: next)
        }
        return ForgottenStep(work: work, next: .events(from: .after(ForgottenScanPosition(type: last.type, event: last.event)), pass: passResult))
    }

    /// Deletes the room's next timeline items, then its timeline structure; `finished` once nothing is left.
    private static func deleteTimeline(of room: RoomId, _ roomNid: RoomNid, rows: Int, in txn: inout WriteTransaction) throws(StoreFailure)
        -> ChunkWork
    {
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
        try txn.execute(ForgottenTokensDelete.room, roomNid, effect: .changes([.roomState: [.room(room)]]))
        return .finished
    }
}

/// Where a run's deletion of one forgotten room stands (the job's memory only, DC 16 "Run").
struct ForgottenScan: Sendable, Equatable {
    /// The room.
    let room: RoomNid
    /// What its next chunk does.
    let stage: ForgottenStage
}

/// What the next chunk of a forgotten room does.
enum ForgottenStage: Sendable, Equatable {
    /// Reads the room's events from a place in `event_room_type` order and deletes the non-state ones.
    case events(from: ForgottenScanStart, pass: ForgottenPass)
    /// A whole pass found no non-state event: the participants' rows of the room that name no event go.
    case participantRows
    /// None of those is left either: the timeline items and structure go.
    case timeline
}

/// Where a pass over a forgotten room's events goes on.
enum ForgottenScanStart: Sendable, Equatable {
    /// At the room's first row.
    case beginning
    /// After a row the pass already read.
    case after(ForgottenScanPosition)
}

/// A row's place in `event_room_type` order: its type, then its integer.
struct ForgottenScanPosition: Sendable, Equatable {
    /// The event's type.
    let type: String
    /// The event.
    let event: EventNid
}

/// Whether the current pass over a forgotten room's events deleted any.
enum ForgottenPass: Sendable, Equatable {
    /// It did: another pass follows, so nothing a lost chunk or a late write left behind survives.
    case deletedSome
    /// Not yet: if it ends so, every non-state event is gone.
    case deletedNone
}

/// What one events chunk did and what the next one does.
private struct ForgottenStep {
    /// The chunk's work.
    let work: ChunkWork
    /// The next stage.
    let next: ForgottenStage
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

/// Reads whether one room's forget mark is stored.
enum ForgottenMarkQuery: StoreQuery {
    /// One room.
    case ofRoom

    /// The compaction job's name and the room ID's bytes, the mark's key.
    typealias Bindings = Parameters<String, [UInt8]>
    /// A hit.
    typealias Row = Int64

    /// The SQL; a seek on `job_mark`'s primary key.
    var sql: StaticString { "SELECT 1 FROM job_mark WHERE job = ?1 AND item = ?2" }
    /// `sync`, reading FabricWork's table.
    var module: SchemaModuleID { .sync }
}

/// One row of a pass over a forgotten room's events.
struct ForgottenScanRow: Sendable, SQLRowDecodable {
    /// The event.
    let event: EventNid
    /// Its type, the first key of the pass's order.
    let type: String
    /// Whether it is a state event, which stays.
    let category: StoredEventCategory

    /// Decodes `event_nid, type, state_key IS NULL`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        event = try row.eventNid(0)
        type = try row.text(1)
        category = try row.int64(2) != 0 ? .message : .state
    }
}

/// Reads a forgotten room's first events in `event_room_type` order, state rows included, so a chunk reads a bounded
/// number of rows however much state the room keeps.
enum ForgottenEventsQuery: StoreQuery {
    /// At most a count.
    case fromStart

    /// The room and the count.
    typealias Bindings = Parameters<RoomNid, Int64>
    /// An event.
    typealias Row = ForgottenScanRow

    /// The SQL.
    var sql: StaticString {
        "SELECT event_nid, type, state_key IS NULL FROM event WHERE room_nid = ?1 ORDER BY type, event_nid LIMIT ?2"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Reads a forgotten room's next events after a place in `event_room_type` order (a seek, then at most a count of
/// rows).
enum ForgottenEventsAfterQuery: StoreQuery {
    /// After a type and integer.
    case after

    /// The room, the place's type and integer, and the count.
    typealias Bindings = Parameters<RoomNid, String, EventNid, Int64>
    /// An event.
    typealias Row = ForgottenScanRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT event_nid, type, state_key IS NULL FROM event WHERE room_nid = ?1 AND (type, event_nid) > (?2, ?3)
        ORDER BY type, event_nid LIMIT ?4
        """
    }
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

/// Drops a forgotten room's accepted third-party invitation tokens with the rest of its history (DC 9.9): the only
/// statement that removes a token.
enum ForgottenTokensDelete: StoreStatement {
    /// Every token of the room.
    case room

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString { "DELETE FROM accepted_invite_token WHERE room_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
