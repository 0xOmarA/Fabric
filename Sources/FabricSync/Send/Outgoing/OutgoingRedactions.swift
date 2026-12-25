package import FabricCore
internal import FabricJSON
package import FabricStore
internal import FabricWork

/// The redactions of a room's queue as the events they target see them (DC 12.7, CR-W14-20): which stored event a
/// queued or sending `sync.redact` targets, and which redactions the server refused.
///
/// A redaction's own `outgoing` row (kind `redaction`, a stored event as target) is the one record: `RedactKind` writes
/// its phase `sending` when the request is about to go out, sync's placement of the redaction event deletes it in the
/// transaction that redacts the target (DC 12.6), a cancel deletes it, and a definitive failure leaves it `failed`
/// while its intent leaves the room's lane (`RedactKind.failing`). So a read of these rows inside the snapshot that
/// reads a timeline page shows a pending redaction exactly until the frame in which the target shows redacted, or the
/// redaction is cancelled or refused. Both reads go through the room's `outgoing_room` index and the primary key.
///
/// ```swift
/// let pending = try OutgoingRedactions.pending(in: room, account: me, in: snapshot)
/// if case .some(let redaction) = pending[event] { ... }   // "Unsending…"
/// ```
package enum OutgoingRedactions {
    /// The queued or sending redaction of each stored event of `room` that one targets, the earliest in queue order
    /// when several do; `account` decides whether each is an unsend of the account's own event or a removal of
    /// another's.
    package static func pending(in room: RoomId, account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> [EventId: PendingRedaction]
    {
        var pending: [EventId: PendingRedaction] = [:]
        for redaction in try rows(of: room, in: snapshot) {
            guard case .event(let target) = redaction.target, pending[target] == nil else {
                continue
            }
            guard let progress = try progress(of: redaction, in: snapshot) else { continue }
            pending[target] = PendingRedaction(
                transaction: redaction.transaction, progress: progress,
                purpose: try purpose(of: target, account: account, in: snapshot), reason: try reason(of: redaction, in: snapshot))
        }
        return pending
    }

    /// The room's live withdrawals, including one targeting a reaction still in the queue.
    static func targets(in room: RoomNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Set<SendTarget> {
        var targets = Set<SendTarget>()
        for row in try snapshot.query(outgoingRedactionQuery, room) {
            let item = try row.record(in: snapshot)
            if try progress(of: item, in: snapshot) != nil { targets.insert(item.target) }
        }
        return targets
    }

    private static func progress(of item: OutgoingRecord, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RedactionProgress? {
        // A redaction held for want of a connection is no longer on its way.
        if case .found(let header) = try IntentRecords.header(of: item.intent, in: snapshot), OutgoingHeld.isHeld(header) { return nil }
        switch item.phase {
        case .queued, .waiting: return .queued
        case .sending, .uploading, .sent: return .sending
        case .blocked, .failed, .withdrawn: return nil
        }
    }

    /// The redactions of `room` that failed for good (refused by the server, given up, a local fault), oldest first, each
    /// until the user dismisses it with `CancelOutgoingCommand`: what the window's alert says ("This message couldn't be
    /// removed." or "This message couldn't be unsent.") with the reason the failure names.
    package static func refusals(in room: RoomId, account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> [RedactionRefusal]
    {
        var refusals: [RedactionRefusal] = []
        for redaction in try rows(of: room, in: snapshot) {
            guard case .event(let target) = redaction.target, case .failed(let failure) = redaction.phase else {
                continue
            }
            refusals.append(
                RedactionRefusal(
                    transaction: redaction.transaction, target: target, purpose: try purpose(of: target, account: account, in: snapshot),
                    failure: failure))
        }
        return refusals
    }

    /// The redaction rows of `room` that target a stored event, in queue order.
    private static func rows(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [OutgoingRecord] {
        guard case .interned(let nid) = try snapshot.lookup(room) else {
            return []
        }
        return try snapshot.query(outgoingRedactionQuery, nid).map { row throws(StoreFailure) in try row.record(in: snapshot) }
    }

    /// An unsend when the account sent `target`, a removal otherwise (a target the store lacks counts as another's).
    private static func purpose(of target: EventId, account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> RedactionPurpose
    {
        guard case .interned(let reference) = try snapshot.lookup(target), case .interned(let own) = try snapshot.lookup(account),
            let sender = try snapshot.query(redactionTargetSenderQuery, reference.nid).first
        else {
            return .removal
        }
        return sender == own ? .unsend : .removal
    }

    /// The reason the redaction states, from its row's content (`{"reason": …}` or `{}`).
    private static func reason(of record: OutgoingRecord, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> StatedReason {
        let content = try OutgoingRows.content(of: record, in: snapshot)
        guard case .string(let text)? = content["reason"] else {
            return .none
        }
        return .stated(text)
    }
}

/// A redaction on its way to the server, as the event it targets carries it (CR-W14-20). It is not an
/// `OutgoingPhase` of the event, which was sent long ago.
package struct PendingRedaction: Sendable, Hashable {
    /// The redaction's own transaction ID: its `outgoing` row, which a cancel names.
    package let transaction: TransactionId
    /// Whether its request is going out.
    package let progress: RedactionProgress
    /// Whether it takes back the account's own message or removes another's.
    package let purpose: RedactionPurpose
    /// The reason it carries.
    package let reason: StatedReason

    /// A pending redaction from its parts; `OutgoingRedactions` builds them, tests build the ones they expect.
    package init(transaction: TransactionId, progress: RedactionProgress, purpose: RedactionPurpose, reason: StatedReason) {
        self.transaction = transaction
        self.progress = progress
        self.purpose = purpose
        self.reason = reason
    }
}

/// Where a pending redaction stands.
package enum RedactionProgress: Sendable, Hashable {
    /// Waiting: offline, or behind the room's earlier items.
    case queued
    /// Its request is going out, or the server took it and sync has not placed it yet.
    case sending
}

/// What a redaction does to its target, which words it ("Unsending…", "being removed").
package enum RedactionPurpose: Sendable, Hashable {
    /// Undo Send…: the account's own event.
    case unsend
    /// Remove…: another member's event.
    case removal
}

/// A redaction that failed for good, kept until the user dismisses it (CR-W14-20).
package struct RedactionRefusal: Sendable, Hashable {
    /// The redaction's transaction ID, which dismissing it cancels.
    package let transaction: TransactionId
    /// The event it would have redacted.
    package let target: EventId
    /// Whether it was an unsend or a removal.
    package let purpose: RedactionPurpose
    /// Why it failed: the server's code, a give-up or a fault on this Mac.
    package let failure: SendFailure

    package init(transaction: TransactionId, target: EventId, purpose: RedactionPurpose, failure: SendFailure) {
        self.transaction = transaction
        self.target = target
        self.purpose = purpose
        self.failure = failure
    }
}

/// The redaction rows of one room in queue order (hot: per timeline read of the room;
/// `outgoing_room`).
/// Per timeline read of a room.
/// One room's redactions.
/// Binds the room.
/// Kind 5 is a redaction of an event or a pending transaction.
private let outgoingRedactionQuery: some StoreQuery<RoomNid, OutgoingRow> = SyncModule.query(
    """
    SELECT txn_id, intent_id, room_nid, lane_seq, kind, target_kind, target_event_nid, target_txn, thread_root_nid,
           content, phase, progress, failure, event_nid, created_commit
    FROM outgoing WHERE room_nid = ?1 AND kind = 5 ORDER BY created_commit, lane_seq
    """
)

/// The sender of a stored event (point read by `event_nid`).
/// Per pending redaction in a timeline read.
private let redactionTargetSenderQuery: some StoreQuery<EventNid, UserNid> = SyncModule.query("SELECT sender_nid FROM event WHERE event_nid = ?1")
