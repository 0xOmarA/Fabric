package import FabricCore
internal import FabricJSON
package import FabricProtocol
package import FabricStore
internal import FabricWork

/// Reconciliation (DC 12.6, 7.7): when an event is stored, from any source (sync, pagination, context, fetch by
/// ID), whose event ID matches an outgoing row's recorded event, or whose `unsigned.transaction_id` matches an
/// outgoing row's transaction ID (D10), the same transaction deletes the row and writes `event_txn`, so
/// presentation keeps the item's identity and the item moves to its server position without a flicker or a
/// duplicate. Event ID first, transaction ID second. An outgoing relation's provisional contribution goes in
/// the same transaction as the real relation row arrives (relations mode 2), because deleting the row marks
/// `outgoing` at the target.
///
/// Every writer of events calls it in the transaction that stores them, after its merge, like
/// `ReceiptResolution` and `RedactionCascade`:
///
/// ```swift
/// let outcome = try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn)
/// try OutgoingReconciliation.settle(timeline.envelopes, room: room, account: account, in: &txn)
/// ```
package enum OutgoingReconciliation {
    /// Reconciles the outgoing rows the stored `events` of `room` match; events of other senders never match by
    /// transaction ID (the hint exists only on the sending device's own events).
    package static func settle(_ events: [TimelineEvent], room: RoomId, account: UserId, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .interned(let roomNid) = try txn.lookup(room) else {
            return
        }
        for event in events where event.room == room {
            guard case .interned(let reference) = try txn.lookup(event.eventId) else {
                continue
            }
            if let matched = try txn.query(OutgoingMatchQuery.byEvent, reference.nid).first {
                try reconcile(transaction: matched, event: reference.nid, roomNid: roomNid, in: &txn)
                continue
            }
            guard event.sender == account, case .present(let unsigned) = event.unsigned, case .present(let transaction) = unsigned.transactionId
            else {
                continue
            }
            try reconcile(transaction: transaction.rawValue, event: reference.nid, roomNid: roomNid, in: &txn)
        }
    }

    /// Whether `event` is stored as an event row (the record step reconciles at once when sync was faster).
    static func isStored(_ event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        try !txn.query(StoredEventProbe.byNid, event).isEmpty
    }

    /// Deletes the row of `transaction` (when it belongs to the room) and links the transaction to `event`.
    private static func reconcile(transaction text: String, event: EventNid, roomNid: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard let transaction = try? TransactionId(text), case .found(let record) = try OutgoingRows.record(of: transaction, in: txn),
            record.roomNid == roomNid
        else {
            return
        }
        let live: [UInt8]? =
            switch try IntentRecords.header(of: record.intent, in: txn) {
            case .found: record.intent.bytes
            case .noRow: nil
            }
        try txn.execute(EventTransactionInsert.link, Parameters(transaction.rawValue, event, live), effect: .bookkeeping)
        try OutgoingRows.delete(record, in: &txn)
    }
}

/// Whether an event row exists.
enum StoredEventProbe: StoreQuery {
    /// By the event's integer.
    case byNid

    /// The event.
    typealias Bindings = EventNid
    /// The event's integer.
    typealias Row = EventNid

    /// The SQL.
    var sql: StaticString { "SELECT event_nid FROM event WHERE event_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per recorded send.
    var heat: StatementHeat { .hot }
}
