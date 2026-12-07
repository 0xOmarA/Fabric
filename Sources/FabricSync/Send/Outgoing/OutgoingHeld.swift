package import FabricCore
internal import FabricJSON
package import FabricStore
package import FabricWork

/// Whether Delete can still take an outgoing item back with nothing of it reaching the server (DESIGN 3.12.3): the rule
/// `IntentControl.cancel` applies, read in a snapshot, so the window offers Delete only where the cancel would be honoured.
package enum OutgoingWithdrawal: Sendable, Equatable {
    /// Its request bytes are not frozen, or no request of them left this Mac (the transmission marker is `clear`), or it
    /// failed for good: Delete removes it and nothing reaches the server.
    case possible
    /// A request of it may have left this Mac, or one is on the wire now: Delete would be refused (`too_late_to_cancel`),
    /// so it is not offered.
    case tooLate

    /// The withdrawal of the item whose intent has `header`, in `snapshot`.
    package static func of(_ header: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> OutgoingWithdrawal {
        switch header.state {
        case .failed: return .possible
        case .succeeded, .cancelled, .awaitingObservation: return .tooLate
        case .pending, .parked: break
        }
        let frozen: Bool =
            switch header.kind {
            case SendRoomEventKind.id: SendRoomEventStep(rawValue: header.step).map { $0 == .transmit } ?? true
            case RedactKind.id: RedactStep(rawValue: header.step).map { $0 == .redact } ?? true
            default: true
            }
        guard frozen else {
            return .possible
        }
        return try IntentRecords.nothingLeft(header.id, in: snapshot) ? .possible : .tooLate
    }
}

/// The reactions, edits and deletions of a room's queue that Fabric held because they waited for a connection for over
/// an hour (`ParkReason.noConnection`, DESIGN 3.12.3), as the messages they belong to show them: the message's row says
/// it was not sent and offers Send Now and Delete, which act on the held item's own transaction.
///
/// ```swift
/// let held = try OutgoingHeld.relations(in: room, in: snapshot)
/// if let relation = held[event] { ... }   // "Reaction not sent. There was no connection for over an hour."
/// ```
package enum OutgoingHeld {
    /// The held reaction, edit or deletion of each stored event of `room` that one targets, the earliest in queue order
    /// when several do. One made on a message that was itself not sent yet is held only once that message was sent (the
    /// message is ahead of it in the room's lane), and its `prepare`, a local step before any the hour gates, has by then
    /// rewritten its target to the event the message became, so it shows on that event's row.
    package static func relations(in room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [EventId: HeldRelation] {
        guard case .interned(let nid) = try snapshot.lookup(room) else {
            return [:]
        }
        var held: [EventId: HeldRelation] = [:]
        for row in try snapshot.query(OutgoingHeldQuery.ofRoom, nid) {
            let record = try row.record(in: snapshot)
            guard case .event(let target) = record.target else {
                continue
            }
            guard held[target] == nil, case .found(let header) = try IntentRecords.header(of: record.intent, in: snapshot), isHeld(header) else {
                continue
            }
            let kind: HeldRelationKind
            switch record.kind {
            case .reaction: kind = .reaction
            case .edit: kind = .edit
            case .redaction: kind = .deletion
            // A held vote or poll end shows on the poll as a vote being sent (`PollFold`), not as a held relation.
            case .message, .media, .sticker, .poll, .stateChange, .callSignal, .location, .verification, .pollResponse, .pollEnd: continue
            }
            held[target] = HeldRelation(
                transaction: record.transaction, kind: kind, withdrawal: try OutgoingWithdrawal.of(header, in: snapshot),
                writtenInOlderVersion: try IntentRecords.writtenInOlderVersion(record.intent, in: snapshot))
        }
        return held
    }

    /// Whether `header` is an intent held for want of a connection.
    package static func isHeld(_ header: IntentHeader) -> Bool {
        guard case .parked = header.state, case .known(.noConnection) = header.parkReason else {
            return false
        }
        return true
    }
}

/// A reaction, edit or deletion held for want of a connection, as the message it belongs to carries it.
package struct HeldRelation: Sendable, Hashable {
    /// Its own transaction ID: its `outgoing` row, which Send Now reopens and Delete cancels.
    package let transaction: TransactionId
    /// What it is.
    package let kind: HeldRelationKind
    /// Whether Delete can still take it back.
    package let withdrawal: OutgoingWithdrawal
    /// Whether an older or another build wrote it (U-A-1): its line says so instead of the hour without a connection.
    package let writtenInOlderVersion: Bool

    /// A held relation from its parts.
    package init(transaction: TransactionId, kind: HeldRelationKind, withdrawal: OutgoingWithdrawal, writtenInOlderVersion: Bool = false) {
        self.transaction = transaction
        self.kind = kind
        self.withdrawal = withdrawal
        self.writtenInOlderVersion = writtenInOlderVersion
    }
}

/// What a held relation does to its message.
package enum HeldRelationKind: Sendable, Hashable {
    /// A reaction to it.
    case reaction
    /// An edit of it.
    case edit
    /// Its deletion.
    case deletion
}

/// The reaction, edit and redaction rows of one room that target a stored event, in queue order (hot: per timeline read
/// of the room; `outgoing_room`).
enum OutgoingHeldQuery: StoreQuery {
    /// One room's relations.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// One row.
    typealias Row = OutgoingRow

    /// The SQL: kinds 3, 4 and 5 are `reaction`, `edit` and `redaction`; target kind 2 a stored event.
    var sql: StaticString {
        """
        SELECT txn_id, intent_id, room_nid, lane_seq, kind, target_kind, target_event_nid, target_txn, thread_root_nid,
               content, phase, progress, failure, event_nid, created_commit
        FROM outgoing WHERE room_nid = ?1 AND kind IN (3, 4, 5) AND target_kind = 2 ORDER BY lane_seq
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per timeline read of a room.
    var heat: StatementHeat { .hot }
}

/// The account's own edit while on its way, which its message's row shows at once as Slack's saved edit does.
package enum OutgoingEditEcho {
    /// The plaintext content of the edit `transaction` while it is on its way; nil once held, blocked or failed.
    package static func content(of transaction: TransactionId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [UInt8]? {
        guard case .found(let record) = try OutgoingRows.record(of: transaction, in: snapshot), record.kind == .edit else {
            return nil
        }
        switch record.phase {
        case .queued, .waiting, .uploading, .sending, .sent: break
        case .blocked, .failed, .withdrawn: return nil
        }
        if case .found(let header) = try IntentRecords.header(of: record.intent, in: snapshot), OutgoingHeld.isHeld(header) {
            return nil
        }
        return try snapshot.unseal(record.sealedContent, column: OutgoingContentSealing.column, rowKey: OutgoingContentSealing.rowKey(transaction))
    }
}
