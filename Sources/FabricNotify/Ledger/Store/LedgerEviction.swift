internal import FabricCore
package import FabricStore
package import FabricSync

/// The notification ledger's part in DC 16's eviction (PN 1.7.3, row "DC evicts a timeline range"):
///
/// - a range beside a gap whose notification gap fill is open is never evicted (the fill's gap would take the range's
///   token and page through history the user has seen, while its mention waits);
/// - the room's horizon moves up to the first kept item in the evicting transaction, so every event a later page brings
///   back sorts below it and is never a notification candidate again (PN-S47, PN-T14);
/// - a candidate not yet pruned keeps its event's integer (`event_ref`), since its notification identifier names it;
/// - a history record keeps no integer: it names its message and thread root by event ID, so an evicted message's
///   integer is released like any other (DC 16 "Interning") and its record still opens it from the server (CR-W7-19);
/// - a forgotten room's deleted events' suppressed-ring rows go with them, and its history records (all of them,
///   those of messages evicted before as well) go after its events, at most a chunk's row bound at a time, so the
///   room waits until none is left and the Mentions list never keeps a conversation the user forgot (CR-W7-19,
///   CR-W7-21); the reads leave out a room while it waits (`NotificationHistory`);
/// - the history records and suppressed rings, which outlive their events, are trimmed to the budget in force's share
///   in every compaction run (`LedgerRetention`), so they shrink with the store budget as events do.
///
/// ```swift
/// let participants: [any EvictionParticipant] = [LedgerEvictionParticipant(), ...]
/// ```
package struct LedgerEvictionParticipant: EvictionParticipant {
    /// The participant.
    package init() {}

    /// Refuses a range whose older neighbour is a gap with open gap work.
    package func admits(_ candidate: EvictionCandidate, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .gap(let gap) = candidate.olderNeighbour else {
            return true
        }
        return try !txn.query(GapWorkQuery.ofRoom, candidate.roomNid).contains { $0.gap == gap }
    }

    /// The events a candidate names, as its subject or its thread root.
    package func referencedIntegers(among events: [EventNid], room: RoomNid, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> Set<EventNid>
    {
        var named = Set<EventNid>()
        for event in events {
            for probe in CandidateReferenceProbe.allCases where !(try txn.query(probe, Parameters(room, event))).isEmpty {
                named.insert(event)
                break
            }
        }
        return named
    }

    /// Deletes a forgotten room's deleted events' suppressed-ring rows; an evicted event's history record stays, since
    /// the server still holds the message and the Mentions list opens it from there, and a forgotten room's records go
    /// in `forgottenRoomRowsDeleted`, since the records of messages evicted earlier name no event a chunk deletes.
    package func eventsDeleted(_ deletion: EventDeletion, in txn: inout WriteTransaction) throws(StoreFailure) {
        switch deletion.cause {
        case .eviction:
            return
        case .forgottenRoom:
            for event in deletion.events {
                try txn.execute(ForgottenRingDelete.ofEvent, Parameters(deletion.roomNid, event), effect: CandidateStore.effect(deletion.room))
            }
        }
    }

    /// Deletes at most `chunk.limit` of a forgotten room's history records, through `notify_history_room`.
    package func forgottenRoomRowsDeleted(_ chunk: ForgottenRoomChunk, in txn: inout WriteTransaction) throws(StoreFailure) -> Int {
        let records = try txn.query(ForgottenRoomHistoryQuery.ofRoom, Parameters(chunk.roomNid, Int64(chunk.limit)))
        for record in records {
            try txn.execute(HistoryDelete.row, record, effect: CandidateStore.effect(chunk.room))
        }
        return records.count
    }

    /// Deletes at most `chunk.limit` of the oldest history records of each kind and suppressed rings beyond what the
    /// budget in force pays for (`LedgerRetention.under`).
    package func budgetTrimmed(_ chunk: BudgetTrimChunk, in txn: inout WriteTransaction) throws(StoreFailure) -> Int {
        let retention = LedgerRetention.under(chunk.budget)
        var deleted = 0
        for kind in HistoryKind.allCases where deleted < chunk.limit {
            for record in try txn.query(HistoryPruneQuery.oldest, Parameters(kind, retention.recordsPerKind, Int64(chunk.limit &- deleted))) {
                try txn.execute(HistoryDelete.row, record, effect: .bookkeeping)
                deleted &+= 1
            }
        }
        guard deleted < chunk.limit else {
            return deleted
        }
        for invite in try txn.query(IgnoredRingPruneQuery.oldest, Parameters(retention.ignoredRings, Int64(chunk.limit &- deleted))) {
            try txn.execute(IgnoredRingDelete.row, invite, effect: .bookkeeping)
            deleted &+= 1
        }
        return deleted
    }

    /// Moves the room's horizon up to the first kept item, unless it is already there or above.
    package func rangeEvicted(_ range: EvictedRange, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard let horizon = try txn.query(HorizonQuery.ofRoom, range.roomNid).first else {
            return
        }
        let raised = range.keptFrom.bytes
        guard horizon.key.lexicographicallyPrecedes(raised) else {
            return
        }
        let commit = try txn.storeMeta().commitSeq.value &+ 1
        try txn.execute(
            HorizonWrite.upsert, Parameters(range.roomNid, raised, HorizonCause.eviction, commit, horizon.membershipEpoch),
            effect: CandidateStore.effect(range.room))
    }
}

/// Whether a candidate names an event.
enum CandidateReferenceProbe: StoreQuery, CaseIterable {
    /// As its subject.
    case subject
    /// As its thread root.
    case threadRoot

    /// The room and the event.
    typealias Bindings = Parameters<RoomNid, EventNid>
    /// A hit.
    typealias Row = Int64

    /// The SQL; the subject through the primary key, the thread root through `notify_candidate_open`'s prefix.
    var sql: StaticString {
        switch self {
        case .subject: "SELECT 1 FROM notify_candidate WHERE room_nid = ?1 AND subject_nid = ?2 LIMIT 1"
        case .threadRoot: "SELECT 1 FROM notify_candidate WHERE room_nid = ?1 AND thread_kind = 2 AND thread_root_nid = ?2 LIMIT 1"
        }
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Reads a forgotten room's history records.
enum ForgottenRoomHistoryQuery: StoreQuery {
    /// At most a count of the room's records, of either kind.
    case ofRoom

    /// The room and the count.
    typealias Bindings = Parameters<RoomNid, Int64>
    /// The record.
    typealias Row = Int64

    /// The SQL; through `notify_history_room`, one seek per kind.
    var sql: StaticString { "SELECT record_id FROM notify_history WHERE kind IN (1, 2) AND room_nid = ?1 LIMIT ?2" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Deletes the suppressed-ring row of a forgotten room's deleted event.
enum ForgottenRingDelete: StoreStatement {
    /// By invite.
    case ofEvent

    /// The room and the event.
    typealias Bindings = Parameters<RoomNid, EventNid>

    /// The SQL; through `notify_ring_ignored`'s primary key.
    var sql: StaticString { "DELETE FROM notify_ring_ignored WHERE invite_nid = ?2 AND room_nid = ?1" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}
