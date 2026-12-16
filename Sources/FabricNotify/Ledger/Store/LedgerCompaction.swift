package import FabricCore
package import FabricStore
package import FabricSync

/// The ledger retains event IDs for live candidates. Its history uses Matrix IDs, so records survive
/// missing event rows and must be removed by room when the user forgets a conversation (PN 1.7.3).
package enum LedgerCompaction {
    /// A candidate can name its own event and its thread root.
    package static func references(_ event: EventNid, room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        for probe in CandidateReferenceProbe.allCases where !(try txn.query(probe, Parameters(room, event))).isEmpty {
            return true
        }
        return false
    }

    /// Suppressed rings name the invite's local ID. Delete them before releasing the ID.
    package static func eventsForgotten(
        _ events: [EventNid], room: RoomId, roomNid: RoomNid, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        for event in events {
            try txn.execute(ForgottenRingDelete.ofEvent, Parameters(roomNid, event), effect: CandidateStore.effect(room))
        }
    }

    /// Deletes at most `limit` of a forgotten room's history records, through `notify_history_room`.
    package static func forgetRoomRows(
        _ room: RoomId, roomNid: RoomNid, limit: Int, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> Int {
        guard limit > 0 else { return 0 }
        let records = try txn.query(ForgottenRoomHistoryQuery.ofRoom, Parameters(roomNid, Int64(limit)))
        for record in records {
            try txn.execute(HistoryDelete.row, record, effect: CandidateStore.effect(room))
        }
        return records.count
    }

    /// Deletes at most `limit` of the oldest history records of each kind and suppressed rings beyond what the
    /// budget in force pays for (`LedgerRetention.under`).
    package static func trimHistory(budget: StoreBytes, limit: Int, in txn: inout WriteTransaction) throws(StoreFailure) -> Int {
        guard limit > 0 else { return 0 }
        let retention = LedgerRetention.under(budget)
        var deleted = 0
        for kind in HistoryKind.allCases where deleted < limit {
            for record in try txn.query(HistoryPruneQuery.oldest, Parameters(kind, retention.recordsPerKind, Int64(limit &- deleted))) {
                try txn.execute(HistoryDelete.row, record, effect: .bookkeeping)
                deleted &+= 1
            }
        }
        guard deleted < limit else {
            return deleted
        }
        for invite in try txn.query(IgnoredRingPruneQuery.oldest, Parameters(retention.ignoredRings, Int64(limit &- deleted))) {
            try txn.execute(IgnoredRingDelete.row, invite, effect: .bookkeeping)
            deleted &+= 1
        }
        return deleted
    }
}

/// Whether a candidate names an event.
enum CandidateReferenceProbe: StoreQuery, NotifyStatement, CaseIterable {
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
}

/// Reads a forgotten room's history records.
enum ForgottenRoomHistoryQuery: StoreQuery, NotifyStatement {
    /// At most a count of the room's records, of either kind.
    case ofRoom

    /// The room and the count.
    typealias Bindings = Parameters<RoomNid, Int64>
    /// The record.
    typealias Row = Int64

    /// The SQL; through `notify_history_room`, one seek per kind.
    var sql: StaticString { "SELECT record_id FROM notify_history WHERE kind IN (1, 2) AND room_nid = ?1 LIMIT ?2" }
}

/// Deletes the suppressed-ring row of a forgotten room's deleted event.
enum ForgottenRingDelete: NotifyStatement {
    /// By invite.
    case ofEvent

    /// The room and the event.
    typealias Bindings = Parameters<RoomNid, EventNid>

    /// The SQL; through `notify_ring_ignored`'s primary key.
    var sql: StaticString { "DELETE FROM notify_ring_ignored WHERE invite_nid = ?2 AND room_nid = ?1" }
}
