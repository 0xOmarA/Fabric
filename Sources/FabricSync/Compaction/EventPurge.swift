internal import FabricCore
internal import FabricStore

/// Forget one chunk of non-state events. The room's state remains. Release an event's local ID
/// only after every dependent store has deleted its rows in this same transaction (DC 16).
struct EventPurge {
    /// The forgotten room.
    let room: RoomId
    /// Its local ID.
    let roomNid: RoomNid
    /// Deletes dependent rows and identifies notification references.
    let services: any CompactionServices

    /// Delete derived rows with their inputs. The timeline deletion marks the room dirty.
    func delete(_ events: [EventNid], in txn: inout WriteTransaction) throws(StoreFailure) {
        let redactions = try redactionsNamedByKeptRows(among: events, in: txn)
        for event in events {
            for statement in EventPurgeStatement.allCases {
                try txn.execute(statement, event, effect: statement == .timelineItem ? .changes([.timeline: [.room(room)]]) : .bookkeeping)
            }
        }
        try services.eventsForgotten(events, room: room, roomNid: roomNid, in: &txn)

        // Establish all references before releasing any ID. State redactions stay named permanently.
        let referenced = try events.filter { event throws(StoreFailure) in
            try Self.isNamed(event, room: roomNid, services: services, in: txn)
        }
        let kept = redactions.union(referenced)
        for event in events where !kept.contains(event) {
            try txn.releaseEventReference(event)
        }
        try InterningResidue.record(referenced.filter { !redactions.contains($0) }, in: &txn)
    }

    /// The redactions among `doomed` whose target stays and names them in `redacted_by`, read before the rows go.
    ///
    /// Check each redaction's target directly. Walking every surviving state event would make the
    /// cost of a chunk depend on the size of the room. Targets in this chunk are going away too.
    private func redactionsNamedByKeptRows(among doomed: [EventNid], in txn: borrowing WriteTransaction) throws(StoreFailure) -> Set<EventNid> {
        let leaving = Set(doomed)
        var named = Set<EventNid>()
        for event in doomed {
            guard try txn.query(IsRedaction.byNid, event).first == 1,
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

    /// Both the purge and later residue passes use the same indexed lookups. Receipts, markers,
    /// relations, threads, fetches and notification candidates can still name the ID.
    static func isNamed(
        _ event: EventNid, room roomNid: RoomNid, services: any CompactionServices, in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> Bool {
        for probe in EventReferenceProbe.allCases where !(try txn.query(probe, event)).isEmpty {
            return true
        }
        for probe in RoomEventReferenceProbe.allCases where !(try txn.query(probe, Parameters(roomNid, event))).isEmpty {
            return true
        }
        return try services.references(event, room: roomNid, in: txn)
    }
}

/// Only redactions can be named by the surviving state through `redacted_by`.
private enum IsRedaction: StoreQuery, SyncStatement {
    /// The event being deleted.
    case byNid

    /// Local event ID.
    typealias Bindings = EventNid
    /// One for a redaction, zero for any other type.
    typealias Row = Int64

    /// Look up the type by primary key.
    var sql: StaticString { "SELECT type = 'm.room.redaction' FROM event WHERE event_nid = ?1" }
}

/// Whether one deleted event's integer is still named elsewhere, each a seek of an index or key that leads with the
/// event (Law 11: the cost of one probe does not grow with the room).
/// Runs once per deleted event of a chunk.
enum EventReferenceProbe: StoreQuery, SyncStatement, HotStatement, CaseIterable {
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
}

/// Whether one deleted event's integer is still named by a row of its room.
/// Runs once per deleted event of a chunk.
enum RoomEventReferenceProbe: StoreQuery, SyncStatement, HotStatement, CaseIterable {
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
}

/// The deletions of one doomed event, in an order that never leaves a row naming a deleted one.
enum EventPurgeStatement: SyncStatement, CaseIterable {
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
}
