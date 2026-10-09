internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import FabricWork
internal import os

/// The one owner of a verification send's definitive failure (EI 1.24, DC 12.1, CR-W7-9): `SendRoomEventKind.failing`
/// hands it every send of a room's verification lane that failed for good (the user left the chat or was banned,
/// the server refused the event, a local fault), inside the failing transaction.
///
/// A verification send has no echo row and no preview, so nobody could retry or cancel it, and a failed head
/// would block every later verification in the room (C54). Instead the flow's owner, EI, is told: a flow event's
/// failure ends its flow `done(.failed(.notSent))` (`VerificationInput.sendFailed`), a request's failure is
/// recorded as such a flow for its peer, since no flow exists before the request's event ID. The item's row goes,
/// and so do the flow's later events still queued on the lane, which can no longer mean anything to the peer;
/// the engine removes their intents with the failed one, and the lane moves on to other flows' events.
///
/// ```swift
/// case .verification(let send):
///     return try VerificationLaneFailures(verification: context.verification).handle(send, payload, because: reason, in: &txn)
/// ```
struct VerificationLaneFailures {
    /// EI's flows.
    let verification: VerificationService

    /// Hands the failure of `payload`'s verification send `send` to EI and returns the intents to discard with it.
    func handle(_ send: VerificationSend, _ payload: SendRoomEventPayload, because reason: TerminalReason, in txn: inout WriteTransaction)
        throws(StoreFailure) -> FailureHandling
    {
        let lookup = try OutgoingRows.record(of: payload.transaction, in: txn)
        if case .found(let record) = lookup {
            try OutgoingRows.delete(record, in: &txn)
        }
        switch send {
        case .request(let user):
            try verification.recordUnsentInRoomRequest(to: user, chat: .room(payload.room), reason: reason, in: &txn)
            return .handledByOwner(discarding: [])
        case .flowEvent:
            guard case .found(let record) = lookup, let flow = Self.flow(of: try OutgoingRows.content(of: record, in: txn)) else {
                Log.sync.fault("a failed verification event without its row or flow; its flow is not told")
                return .handledByOwner(discarding: [])
            }
            var discarded: [IntentID] = []
            for row in try txn.query(VerificationQueueQuery.after, Parameters(record.roomNid, record.laneSequence)) {
                let later = try row.record(in: txn)
                guard Self.flow(of: try OutgoingRows.content(of: later, in: txn)) == flow else {
                    continue
                }
                try OutgoingRows.delete(later, in: &txn)
                discarded.append(later.intent)
            }
            try verification.report(.sendFailed(reason), to: flow, in: &txn)
            return .handledByOwner(discarding: discarded)
        }
    }

    /// The flow an in-room verification event belongs to: the request event its `m.relates_to` references.
    private static func flow(of content: JSONObject) -> FlowID? {
        guard case .object(let relation) = content["m.relates_to"], case .string(let text) = relation["event_id"],
            let event = try? EventId(text)
        else {
            return nil
        }
        return FlowID(event: event)
    }
}

/// The verification items of a room queued after a lane position (`outgoing_room`).
private enum VerificationQueueQuery: StoreQuery {
    /// After a position.
    case after

    /// The room and the position.
    typealias Bindings = Parameters<RoomNid, Int64>
    /// One row.
    typealias Row = OutgoingRow

    /// The SQL: kind 11 is `verification`.
    var sql: StaticString {
        """
        SELECT txn_id, intent_id, room_nid, lane_seq, kind, target_kind, target_event_nid, target_txn, thread_root_nid,
               content, phase, progress, failure, event_nid, created_commit
        FROM outgoing WHERE room_nid = ?1 AND kind = 11 AND lane_seq > ?2 ORDER BY lane_seq
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
