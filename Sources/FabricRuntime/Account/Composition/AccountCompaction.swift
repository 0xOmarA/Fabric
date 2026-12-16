package import FabricCore
package import FabricE2EE
internal import FabricNotify
internal import FabricSearch
package import FabricStore
package import FabricSync
internal import FabricVoIP

/// The runtime is the first module that can see all stores affected by Forget. These operations
/// run on the same writer as the sync rows. Nothing here starts an independent transaction.
package struct AccountCompaction: CompactionServices {
    /// Releases a forgotten event's replay index and any stored cleartext.
    private let decryption: DecryptionService

    /// Build the same job for either owner of an account.
    package static func job(
        decryption: DecryptionService, checkpointer: any CompactionCheckpointer, policy: CompactionPolicy = .standard
    ) -> CompactionJob {
        CompactionJob(services: Self(decryption: decryption), policy: policy, checkpointer: checkpointer)
    }

    /// Notification candidates may still reference an event or a thread root.
    package func references(_ event: EventNid, room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        try LedgerCompaction.references(event, room: room, in: txn)
    }

    /// Run all four cleanups before sync releases the event IDs.
    package func eventsForgotten(_ events: [EventNid], room: RoomId, roomNid: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        try LedgerCompaction.eventsForgotten(events, room: room, roomNid: roomNid, in: &txn)
        try SearchCompaction.eventsForgotten(events, room: room, roomNid: roomNid, in: &txn)
        try decryption.eventsForgotten(events, in: &txn)
        for event in events {
            for statement in CallEventDelete.allCases {
                try txn.execute(statement, event, effect: .bookkeeping)
            }
        }
    }

    /// Share the chunk between notification history and entries an older build kept for search.
    /// Neither set of records requires a surviving event row.
    package func forgetRoomRows(_ room: RoomId, roomNid: RoomNid, limit: Int, in txn: inout WriteTransaction) throws(StoreFailure) -> Int {
        guard limit > 0 else { return 0 }
        let history = try LedgerCompaction.forgetRoomRows(room, roomNid: roomNid, limit: limit, in: &txn)
        guard history < limit else { return limit }
        return try history + SearchKeptRows.deleteRows(of: roomNid, limit: limit - history, in: &txn)
    }

    /// Trim only history records and suppressed rings.
    package func trimHistory(budget: StoreBytes, limit: Int, in txn: inout WriteTransaction) throws(StoreFailure) -> Int {
        try LedgerCompaction.trimHistory(budget: budget, limit: limit, in: &txn)
    }

    /// One merge of the account's full-text index.
    package func mergeSearchIndex(in txn: inout WriteTransaction) throws(StoreFailure) -> Bool {
        try SearchCompaction.mergeStep(in: &txn)
    }
}

/// Deletes the call rows of a forgotten room's event.
enum CallEventDelete: VoIPStatement, CaseIterable {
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
}
