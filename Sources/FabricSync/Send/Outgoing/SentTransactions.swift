package import FabricCore
package import FabricStore

/// The transaction an own event was sent under from this device, as the store links them (`event_txn`, DC 3.3, 12.6):
/// the link is written in the transaction that stores the event or records the send's answer, whichever comes second
/// (`OutgoingReconciliation`, `SendRecording`), and goes only with the event itself (`EventPurge`). A timeline names
/// the row of such an event by its transaction, the name its echo had, so the row a person sees while the message is on
/// its way is the row of the sent message, whichever of the send's answer and the event's arrival comes first.
///
/// ```swift
/// let name = try SentTransactions.transaction(of: nid, in: snapshot)   // nil: not sent from this device
/// ```
package enum SentTransactions {
    /// The transaction `event` was sent under from this device; nil when it was not (another device's message, a
    /// message of this account stored before this device sent it, any other sender's event).
    package static func transaction(of event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> TransactionId? {
        guard let text = try snapshot.query(SentTransactionQuery.byEvent, event).first else {
            return nil
        }
        return try? TransactionId(text)
    }

    /// The events the store placed `transactions` as: each transaction it links to an event, by its event ID. A
    /// transaction it does not link (a send still on its way, deleted unsent, or failed) is not there.
    package static func events(sentAs transactions: Set<TransactionId>, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> [TransactionId: EventId]
    {
        var events: [TransactionId: EventId] = [:]
        for transaction in transactions {
            guard let nid = try snapshot.query(EventTransactionQuery.byTransaction, transaction.rawValue).first,
                case .interned(let event) = try snapshot.identifier(of: nid)
            else {
                continue
            }
            events[transaction] = event
        }
        return events
    }
}

/// Reads `event_txn` by its event.
private enum SentTransactionQuery: StoreQuery {
    /// The transaction of an event.
    case byEvent

    /// The event's integer.
    typealias Bindings = EventNid
    /// The transaction ID.
    typealias Row = String

    /// The SQL: `event_nid` is unique, so the lookup is one index probe.
    var sql: StaticString { "SELECT txn_id FROM event_txn WHERE event_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per own event of a timeline page.
    var heat: StatementHeat { .hot }
}
