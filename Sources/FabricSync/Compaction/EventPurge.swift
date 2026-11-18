internal import FabricCore
internal import FabricStore

/// Deletes events and everything derived from them inside a compaction chunk (DC 16 "Events of encrypted rooms",
/// "Interning"): the raw event, its relation, effective-content, thread and reaction rows, its own transaction ID, its
/// arrival journal rows (agent access 8.2), and
/// through the participants its search rows, decrypted payload and replay-guard row; then its `event_ref` row unless a
/// kept row still names its integer. An integer kept only because a kept row named it is recorded as interning residue
/// (`InterningResidue`), which a later compaction run releases once nothing names it any more, so the residue stays
/// bounded by the rows that name it and does not grow with every event an eviction ever saw named.
///
/// For eviction, some events must keep their row although they leave the timeline (pins): a state event (the room's state and
/// member tables name it), the room's latest event, an event the outbox names, a redaction (a kept event's
/// `redacted_by`), an event a participant still reads, and, for eviction, every event joined by a relation to an
/// event that stays, in either direction, so no kept relation, aggregate or edit ever names a deleted row. A pinned
/// event is "known but unplaced" (DC 3.3): a later page places it again. A forgotten room pins nothing: its whole
/// non-state history goes, and the caller never hands over a state event.
///
/// Every deletion here is bookkeeping: the derived rows go with their inputs in the same statement set, so no
/// projection has anything left to recompute, and the timeline's own writes mark the room.
struct EventPurge {
    /// The room.
    let room: RoomId
    /// Its integer.
    let roomNid: RoomNid
    /// Why the events go.
    let cause: DeletionCause
    /// The targets whose rows follow.
    let participants: [any EvictionParticipant]

    /// Deletes `events` (pinned ones keep their rows) and reports what happened.
    func delete(_ events: [EventNid], in txn: inout WriteTransaction) throws(StoreFailure) -> PurgeReport {
        guard !events.isEmpty else {
            return PurgeReport(deleted: [], pinned: [], releasedIntegers: 0)
        }
        let pinned = try pins(of: events, in: txn)
        let doomed = events.filter { !pinned.contains($0) }
        let namedRedactions = try redactionsNamedByKeptRows(among: doomed, in: txn)
        let deletion = EventDeletion(room: room, roomNid: roomNid, events: doomed, cause: cause)
        for participant in participants {
            try participant.eventsWillBeDeleted(deletion, in: &txn)
        }
        for event in doomed {
            for statement in EventPurgeStatement.allCases {
                try txn.execute(statement, event, effect: statement == .timelineItem ? .changes([.timeline: [.room(room)]]) : .bookkeeping)
            }
        }
        for participant in participants {
            try participant.eventsDeleted(deletion, in: &txn)
        }
        let named = try referenced(doomed, in: txn)
        let kept = named.union(namedRedactions)
        var released = 0
        for event in doomed where !kept.contains(event) {
            try txn.releaseEventReference(event)
            released += 1
        }
        try InterningResidue.record(doomed.filter { named.contains($0) && !namedRedactions.contains($0) }, in: &txn)
        return PurgeReport(deleted: doomed, pinned: pinned, releasedIntegers: released)
    }

    /// The events among `events` that keep their row.
    private func pins(of events: [EventNid], in txn: borrowing WriteTransaction) throws(StoreFailure) -> Set<EventNid> {
        if case .forgottenRoom = cause {
            return []
        }
        var pinned = Set<EventNid>()
        for event in events {
            if let shape = try txn.query(EventShapeQuery.byNid, event).first, shape.keepsRow {
                pinned.insert(event)
            }
        }
        for row in try txn.query(RoomEventReferenceQuery.latestEvent, roomNid) {
            pinned.insert(row)
        }
        for row in try txn.query(RoomEventReferenceQuery.outgoing, roomNid) {
            pinned.insert(row)
        }
        for participant in participants {
            pinned.formUnion(try participant.pinnedRows(among: events, room: roomNid, in: txn))
        }
        return try closed(pinned, over: Set(events), in: txn)
    }

    /// Extends the pins along relations until stable: an event related to a kept event (outside `events`, or pinned)
    /// in either direction keeps its row too.
    private func closed(_ pinned: Set<EventNid>, over events: Set<EventNid>, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> Set<EventNid>
    {
        var result = pinned
        var edges: [EventNid: [EventNid]] = [:]
        for event in events {
            let neighbours = try txn.query(RelationNeighbourQuery.target, event) + txn.query(RelationNeighbourQuery.relating, event)
            edges[event] = neighbours
            if neighbours.contains(where: { !events.contains($0) }) {
                result.insert(event)
            }
        }
        var pending = Array(result.intersection(events))
        while let next = pending.popLast() {
            for neighbour in edges[next] ?? [] where events.contains(neighbour) && result.insert(neighbour).inserted {
                pending.append(neighbour)
            }
        }
        return result
    }

    /// The redactions among `doomed` whose target stays and names them in `redacted_by`, read before the rows go.
    ///
    /// Only a forgotten room deletes redactions (eviction pins them all), and its kept rows are its state events, so
    /// each doomed redaction's own target is looked at: one seek per redaction, never a walk of the room's events,
    /// which would grow with the state the room keeps (Law 11, DC 17). A target deleted in the same chunk names
    /// nothing afterwards.
    private func redactionsNamedByKeptRows(among doomed: [EventNid], in txn: borrowing WriteTransaction) throws(StoreFailure) -> Set<EventNid> {
        guard case .forgottenRoom = cause else {
            return []
        }
        let leaving = Set(doomed)
        var named = Set<EventNid>()
        for event in doomed {
            guard let shape = try txn.query(EventShapeQuery.byNid, event).first, shape.isRedaction,
                let redaction = try txn.query(RelationEventQuery.byNid, event).first, case .redacts(let target) = redaction.link,
                case .interned(let reference) = try txn.lookup(target), !leaving.contains(reference.nid),
                let stored = try txn.query(RelationEventQuery.byNid, reference.nid).first, stored.redaction == .redacted(by: event)
            else {
                continue
            }
            named.insert(event)
        }
        return named
    }

    /// The deleted events whose integer a kept row still names: an own receipt or marker, the fully-read marker, a
    /// relation, a thread's latest reply or unread scope, an `event_fetch` row, or a participant's row (a notification
    /// candidate).
    ///
    /// Each event is looked up through an index of the naming table (`receipt_event`, `receipt_thread_root`,
    /// `receipt_outbox_event`, `receipt_outbox_thread_root`, `thread_summary_latest` and the tables' own keys), a
    /// handful of seeks per event, never a read of every receipt, own marker or thread of the room, so a chunk's cost
    /// does not grow with the members holding a receipt or the threads the room has (Law 11, DC 17). It runs after
    /// the purge statements, so a thread rooted at a deleted event (its summary and its order) is gone by then and
    /// names nothing: no probe asks for it.
    private func referenced(_ events: [EventNid], in txn: borrowing WriteTransaction) throws(StoreFailure) -> Set<EventNid> {
        guard !events.isEmpty else {
            return []
        }
        var kept = Set<EventNid>()
        for event in events where try Self.isNamed(event, room: roomNid, in: txn) {
            kept.insert(event)
        }
        for participant in participants {
            kept.formUnion(try participant.referencedIntegers(among: events, room: roomNid, in: txn))
        }
        return kept
    }
}

extension EventPurge {
    /// Whether a kept row of the store names `event`'s integer, `roomNid` being the room the event was received in.
    static func isNamed(_ event: EventNid, room roomNid: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        for probe in EventReferenceProbe.allCases where !(try txn.query(probe, event)).isEmpty {
            return true
        }
        for probe in RoomEventReferenceProbe.allCases where !(try txn.query(probe, Parameters(roomNid, event))).isEmpty {
            return true
        }
        return false
    }
}

/// What one purge did.
struct PurgeReport: Sendable, Equatable {
    /// Events whose rows were deleted.
    let deleted: [EventNid]
    /// Events that kept their rows.
    let pinned: Set<EventNid>
    /// `event_ref` rows deleted.
    let releasedIntegers: Int
}

/// Whether an event's row must stay because of what it is.
struct EventShape: Sendable, SQLRowDecodable {
    /// A state event: the room's state and member tables name it.
    let isState: Bool
    /// `m.room.redaction`: a kept event's `redacted_by` may name it.
    let isRedaction: Bool

    /// Decodes `state_key IS NOT NULL, type = 'm.room.redaction'`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        isState = try row.int64(0) != 0
        isRedaction = try row.int64(1) != 0
    }

    /// Whether the row stays.
    var keepsRow: Bool {
        isState || isRedaction
    }
}

/// Reads an event's shape.
enum EventShapeQuery: StoreQuery {
    /// By integer.
    case byNid

    /// The event.
    typealias Bindings = EventNid
    /// The shape.
    typealias Row = EventShape

    /// The SQL.
    var sql: StaticString {
        "SELECT state_key IS NOT NULL, type = 'm.room.redaction' FROM event WHERE event_nid = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The events a room's rows pin, read once per eviction chunk (each through the room's own key or index).
enum RoomEventReferenceQuery: StoreQuery {
    /// The room's latest event.
    case latestEvent
    /// Events the room's outbox names (sent events and edit targets).
    case outgoing

    /// The room.
    typealias Bindings = RoomNid
    /// An event.
    typealias Row = EventNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .latestEvent: "SELECT latest_event_nid FROM room_summary WHERE room_nid = ?1 AND latest_event_nid IS NOT NULL"
        case .outgoing:
            """
            SELECT event_nid FROM outgoing WHERE room_nid = ?1 AND event_nid IS NOT NULL
            UNION SELECT target_event_nid FROM outgoing WHERE room_nid = ?1 AND target_event_nid IS NOT NULL
            """
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Whether one deleted event's integer is still named elsewhere, each a seek of an index or key that leads with the
/// event (Law 11: the cost of one probe does not grow with the room).
enum EventReferenceProbe: StoreQuery, CaseIterable {
    /// A relation targets it.
    case relationTarget
    /// A receipt names it (`receipt_event`).
    case receipt
    /// A threaded receipt's thread is rooted at it (`receipt_thread_root`).
    case receiptThread
    /// A desired own marker names it (`receipt_outbox_event`).
    case ownMarker
    /// A desired own marker's thread is rooted at it (`receipt_outbox_thread_root`).
    case ownMarkerThread
    /// A thread summary's latest reply is it (`thread_summary_latest`).
    case threadSummaryLatest

    /// The event.
    typealias Bindings = EventNid
    /// A hit.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .relationTarget: "SELECT 1 FROM event_relation WHERE target_nid = ?1 LIMIT 1"
        case .receipt: "SELECT 1 FROM receipt WHERE event_nid = ?1 LIMIT 1"
        case .receiptThread: "SELECT 1 FROM receipt WHERE thread = 3 AND thread_root_nid = ?1 LIMIT 1"
        case .ownMarker: "SELECT 1 FROM receipt_outbox WHERE event_nid = ?1 LIMIT 1"
        case .ownMarkerThread: "SELECT 1 FROM receipt_outbox WHERE thread = 3 AND thread_root_nid = ?1 LIMIT 1"
        case .threadSummaryLatest: "SELECT 1 FROM thread_summary WHERE latest_nid = ?1 LIMIT 1"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs once per deleted event of a chunk.
    var heat: StatementHeat { .hot }
}

/// Whether one deleted event's integer is still named by a row of its room.
enum RoomEventReferenceProbe: StoreQuery, CaseIterable {
    /// A fetch-by-ID record of the room names its ID.
    case fetchRecord
    /// A thread unread scope of the room is rooted at it.
    case unreadRoot
    /// The room's fully-read marker is at it (the table's key).
    case fullyRead

    /// The room and the event.
    typealias Bindings = Parameters<RoomNid, EventNid>
    /// A hit.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .fetchRecord:
            "SELECT 1 FROM event_fetch WHERE room_nid = ?1 AND event_id = (SELECT event_id FROM event_ref WHERE event_nid = ?2) LIMIT 1"
        case .unreadRoot: "SELECT 1 FROM room_unread WHERE room_nid = ?1 AND thread = 3 AND root_nid = ?2 LIMIT 1"
        case .fullyRead: "SELECT 1 FROM fully_read WHERE room_nid = ?1 AND event_nid = ?2"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs once per deleted event of a chunk.
    var heat: StatementHeat { .hot }
}

/// Reads the events one relation step away.
enum RelationNeighbourQuery: StoreQuery {
    /// The event this one relates to.
    case target
    /// The events relating to this one.
    case relating

    /// The event.
    typealias Bindings = EventNid
    /// A neighbour.
    typealias Row = EventNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .target: "SELECT target_nid FROM event_relation WHERE relating_nid = ?1"
        case .relating: "SELECT relating_nid FROM event_relation WHERE target_nid = ?1"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The deletions of one doomed event, in an order that never leaves a row naming a deleted one.
enum EventPurgeStatement: StoreStatement, CaseIterable {
    /// Its relation row.
    case relation
    /// What its relation was, when it was removed.
    case redactedRelation
    /// Reactions aggregated on it (every relating event goes with it).
    case aggregates
    /// Its effective content.
    case effective
    /// Its thread assignment.
    case thread
    /// Its slot in a thread order.
    case threadItem
    /// A thread rooted at it.
    case threadSummary
    /// The thread order rooted at it.
    case threadOrder
    /// The thread gaps rooted at it.
    case threadGaps
    /// The thread continuity rooted at it.
    case threadState
    /// Its slot in the room's timeline, when it still has one.
    case timelineItem
    /// Its own transaction ID.
    case transaction
    /// Its arrival journal rows, its settle rows included (agent access 8.2): no journal row keeps the `event_ref`
    /// row alive or names an event that is gone (R2-PERFORMANCE-07).
    case arrival
    /// The raw event.
    case event

    /// The event.
    typealias Bindings = EventNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .relation: "DELETE FROM event_relation WHERE relating_nid = ?1"
        case .redactedRelation: "DELETE FROM redacted_relation WHERE event_nid = ?1"
        case .aggregates: "DELETE FROM reaction_aggregate WHERE target_nid = ?1"
        case .effective: "DELETE FROM event_effective WHERE event_nid = ?1"
        case .thread: "DELETE FROM event_thread WHERE event_nid = ?1"
        case .threadItem: "DELETE FROM thread_item WHERE event_nid = ?1"
        case .threadSummary: "DELETE FROM thread_summary WHERE root_nid = ?1"
        case .threadOrder: "DELETE FROM thread_item WHERE root_nid = ?1"
        case .threadGaps: "DELETE FROM thread_gap WHERE root_nid = ?1"
        case .threadState: "DELETE FROM thread_state WHERE root_nid = ?1"
        case .timelineItem: "DELETE FROM timeline_item WHERE event_nid = ?1"
        case .transaction: "DELETE FROM event_txn WHERE event_nid = ?1"
        case .arrival: "DELETE FROM access_arrival WHERE event_nid = ?1"
        case .event: "DELETE FROM event WHERE event_nid = ?1"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
