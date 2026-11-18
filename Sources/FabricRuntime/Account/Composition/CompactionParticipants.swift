package import FabricCore
package import FabricE2EE
internal import FabricNotify
internal import FabricSearch
package import FabricStore
package import FabricSync
internal import FabricVoIP

/// The compaction job of one account as the owner registers it (DC 16, backbone 10.3): FabricSync's job over the
/// participants whose rows follow evicted and forgotten events, which only the runtime can see together (G2): the
/// notification ledger (FabricNotify), the message index (FabricSearch), the decryption tables (FabricE2EE) and the
/// call history (FabricVoIP).
///
/// The host's `evict` line builds the same job with a lowered policy (PN 4.3).
///
/// ```swift
/// try jobs.register(AccountCompaction.job(account: me, decryption: decryption, clock: clock, checkpointer: wal))
/// ```
package enum AccountCompaction {
    /// The job for `account`'s store under `policy`.
    package static func job(
        account: UserId, decryption: DecryptionService, clock: any FabricE2EE.HomeserverClock, checkpointer: any CompactionCheckpointer,
        policy: CompactionPolicy = .standard
    ) -> CompactionJob {
        CompactionJob(account: account, participants: participants(decryption: decryption), clock: clock, policy: policy, checkpointer: checkpointer)
    }

    /// The participants, in the order their rows go.
    package static func participants(decryption: DecryptionService) -> [any EvictionParticipant] {
        [LedgerEvictionParticipant(), SearchEvictionParticipant(), DecryptionEvictionParticipant(decryption: decryption), CallHistoryEvictionParticipant()]
    }
}

/// The message index follows deleted events (FabricSearch cannot import FabricSync, so the runtime adapts it).
package struct SearchEvictionParticipant: EvictionParticipant {
    /// The participant.
    package init() {}

    /// Waits for the messages the search file may not hold yet: while its move has not finished, or while an outbox
    /// row for one is newer than the file's applied commit (DC 3.6 "search_kept", `SearchKeptTrigger`); the walk keeps
    /// them only while the store is within the policy's allowance past its budget.
    package func waitsInPlace(among events: [EventNid], room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Set<EventNid>
    {
        try SearchKeptTrigger.held(among: events, in: txn)
    }

    /// An evicted message keeps its `search_kept` row, written while its rows are still there; a forgotten room's
    /// events keep none (DC 3.6 "search_kept").
    package func eventsWillBeDeleted(_ deletion: EventDeletion, in txn: inout WriteTransaction) throws(StoreFailure) {
        try SearchEviction.eventsWillBeDeleted(deletion.events, roomNid: deletion.roomNid, cause: Self.cause(of: deletion), in: &txn)
    }

    /// Deletes the events' documents and pending rows of the old index and updates coverage.
    package func eventsDeleted(_ deletion: EventDeletion, in txn: inout WriteTransaction) throws(StoreFailure) {
        try SearchEviction.eventsDeleted(
            deletion.events, room: deletion.room, roomNid: deletion.roomNid, cause: Self.cause(of: deletion), in: &txn)
    }

    /// The search side's name for why events went.
    private static func cause(of deletion: EventDeletion) -> SearchDeletionCause {
        switch deletion.cause {
        case .eviction: .evicted
        case .forgottenRoom: .roomForgotten
        }
    }

    /// Deletes a forgotten room's `search_kept` rows, those of messages evicted before it was forgotten, a chunk at a
    /// time (DC 3.6 "search_kept"). Its results are hidden from the moment it is forgotten: the reader's check refuses
    /// a forgotten conversation.
    package func forgottenRoomRowsDeleted(_ chunk: ForgottenRoomChunk, in txn: inout WriteTransaction) throws(StoreFailure) -> Int {
        try SearchKeptRows.deleteRows(of: chunk.roomNid, limit: chunk.limit, in: &txn)
    }

    /// One FTS5 `merge` step.
    package func maintenanceStep(in txn: inout WriteTransaction) throws(StoreFailure) -> MaintenanceStep {
        try SearchEviction.mergeStep(in: &txn) ? .worked : .nothingToDo
    }
}

/// The decryption tables follow deleted events (EI 1.5, 1.20, D4a): an undecryptable event stays in place, an evicted
/// event's decrypted payload and replay-guard row leave with it, and a forgotten room's undecryptable rows go too.
package struct DecryptionEvictionParticipant: EvictionParticipant {
    /// EI's service.
    let decryption: DecryptionService

    /// The participant over `decryption`.
    package init(decryption: DecryptionService) {
        self.decryption = decryption
    }

    /// Undecryptable events: no session is held, so a later page could not decrypt them (DC 16).
    package func heldInPlace(among events: [EventNid], room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Set<EventNid> {
        var held = Set<EventNid>()
        for event in events {
            if case .found = try UndecryptableStore.reason(of: event, in: txn) {
                held.insert(event)
            }
        }
        return held
    }

    /// `eventsEvicted` or `eventsForgotten`, in the deleting transaction.
    package func eventsDeleted(_ deletion: EventDeletion, in txn: inout WriteTransaction) throws(StoreFailure) {
        switch deletion.cause {
        case .eviction: try decryption.eventsEvicted(deletion.events, in: &txn)
        case .forgottenRoom: try decryption.eventsForgotten(deletion.events, in: &txn)
        }
    }
}

/// The call history follows deleted events: an evicted call event keeps its row (the history reads it), a forgotten
/// room's call rows go with its events.
package struct CallHistoryEvictionParticipant: EvictionParticipant {
    /// The participant.
    package init() {}

    /// Call invites and call events among `events`.
    package func pinnedRows(among events: [EventNid], room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Set<EventNid> {
        var pinned = Set<EventNid>()
        for event in events {
            for probe in CallEventProbe.allCases where !(try txn.query(probe, event)).isEmpty {
                pinned.insert(event)
                break
            }
        }
        return pinned
    }

    /// A forgotten room's call rows.
    package func eventsDeleted(_ deletion: EventDeletion, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .forgottenRoom = deletion.cause else {
            return
        }
        for event in deletion.events {
            for statement in CallEventDelete.allCases {
                try txn.execute(statement, event, effect: .bookkeeping)
            }
        }
    }
}

/// Whether a call row names an event.
enum CallEventProbe: StoreQuery, CaseIterable {
    /// As a call's invite (`call_by_invite`).
    case invite
    /// As a call event.
    case callEvent

    /// The event.
    typealias Bindings = EventNid
    /// A hit.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .invite: "SELECT 1 FROM call WHERE invite_event_nid = ?1"
        case .callEvent: "SELECT 1 FROM call_event WHERE event_nid = ?1"
        }
    }
    /// `voip`.
    var module: SchemaModuleID { .voip }
}

/// Deletes the call rows of a forgotten room's event.
enum CallEventDelete: StoreStatement, CaseIterable {
    /// Its call event row.
    case callEvent
    /// The call it invited to.
    case call

    /// The event.
    typealias Bindings = EventNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .callEvent: "DELETE FROM call_event WHERE event_nid = ?1"
        case .call: "DELETE FROM call WHERE invite_event_nid = ?1"
        }
    }
    /// `voip`.
    var module: SchemaModuleID { .voip }
}
