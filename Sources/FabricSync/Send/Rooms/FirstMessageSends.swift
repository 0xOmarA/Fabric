package import FabricCore
package import FabricStore
package import FabricWork

/// The first message of a room the user only now entered (agent access 15.8): the message a direct chat Fabric creates
/// carries (`OpenDMCommand` version 2) and the message an accepted invitation carries (`MembershipCommand` version 2).
/// It is queued as a dependent send in the transaction that records the room or the join, so it is sent once the room
/// is the user's, even when the process stops in between, and never when the creation or the join failed; its operation
/// then reads the send's own end.
///
/// ```swift
/// try FirstMessageSends(creator: sends).queue(message, in: room, in: &txn)   // in the step that records the room
/// switch try FirstMessageSends.reading(of: message, in: snapshot) { case .sent(let event): ... }
/// ```
package struct FirstMessageSends: Sendable {
    /// Creates the send intents.
    let creator: IntentCreator

    /// Sends created through `creator`.
    package init(creator: IntentCreator) {
        self.creator = creator
    }

    /// Queues `message` in `room` as the import of its send would: one send intent on the room's lane, of the message's
    /// own send ID and of the source of the intent whose step `txn` commits (so an agent's message is that agent's
    /// operation, whose park the attention notice and Settings' "Needs you" show), and its `outgoing` row at the intent's
    /// lane position, keyed by the message's transaction, so the send waits for the join, the encryption and the members
    /// like any first message (DC 12.4) and is never queued twice. For an agent's command the send is also kept as that
    /// agent's command (`AgentCommands`), so how it ended stays known once the engine deletes its row: a message the user
    /// cancelled or dismissed reads as not sent, never as on its way.
    package func queue(_ message: FirstMessage, in room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        let type: EventType
        do throws(IdentifierError) {
            type = try EventType("m.room.message")
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "m.room.message is not a valid event type"))
        }
        let source = try Self.source(of: txn)
        let payload = SendRoomEventPayload(
            room: room, lane: .room, transaction: message.transaction, eventType: type, target: .none, media: .none, stage: .fresh,
            confinement: message.confinement)
        let id = IntentID(message.send)
        let new = NewIntent<SendRoomEventKind>(
            id: id, payload: payload, key: IdempotencyKey(kind: SendRoomEventKind.id, natural: id.bytes), source: source, dependencies: [],
            trace: TraceID.random())
        guard case .inserted(let inserted) = try creator.insert(new, in: &txn) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a first message's send intent ID already exists"))
        }
        // The message keeps the hour of the person's act: the chat's creation or the join that carried it.
        if case .intent(let creating, _) = txn.origin {
            try creator.inheritBound(of: creating, to: inserted, in: &txn)
        }
        try OutgoingRows.insert(
            NewOutgoing(
                transaction: message.transaction, intent: inserted, room: room, laneSequence: try LanePosition.of(inserted, in: txn), kind: .message,
                target: .none, thread: .main, content: message.content),
            in: &txn)
        if case .command(let origin) = source, case .agentAccess = origin {
            let command = SendRoomEventCommand(room: room, transaction: message.transaction, eventType: type, content: message.content)
            try AgentCommands.record(message.send, kind: InboxCommandKind(SendRoomEventCommand.kind.rawValue), payload: command.jsonValue(), origin: origin, in: &txn)
        }
    }

    /// The source of the intent whose step `txn` commits (its commit origin names it), which the first message's send
    /// takes; internal work when the transaction names none.
    static func source(of txn: borrowing WriteTransaction) throws(StoreFailure) -> IntentSource {
        guard case .intent(let intent, _) = txn.origin, case .found(let source) = try IntentRecords.source(of: intent, in: txn) else {
            return .internalWork
        }
        return source
    }

    /// Where `message`'s send is: its live intent's park or failure first; then its outgoing row's phase (its event once
    /// sent); then the event its transaction placed; and once neither is kept, how the send's intent ended
    /// (`AgentCommands`): a send deleted after it succeeded was sent (its event is no longer stored), one cancelled or
    /// dismissed was not, and a confined one withheld from a room known encrypted (`SendConfinement`, ended
    /// `preconditionFailed`) was withheld. A send nothing names any more (its kept end trimmed) counts as sent with no
    /// event: the room is the user's and nothing says otherwise. Read only once the message was queued: before, nothing
    /// names it either.
    package static func reading(of message: FirstMessage, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> FirstMessageReading {
        if case .found(let header) = try IntentRecords.header(of: IntentID(message.send), in: snapshot) {
            switch header.state {
            case .parked:
                guard case .known(let reason) = header.parkReason else {
                    return .waiting(.forOwner)
                }
                switch KindStatus.parked(reason, opening: message.send) {
                case .needsUser(let needs): return .needsUser(needs)
                case .waiting(let wait): return .waiting(wait)
                case .queued, .running, .succeeded, .failed, .cancelled: return .waiting(.forOwner)
                }
            case .failed:
                if case .known(.preconditionFailed) = header.terminalReason, case .unencryptedRooms = message.confinement {
                    return .withheld
                }
                return .notSent
            case .cancelled:
                return .notSent
            case .pending, .awaitingObservation, .succeeded:
                break
            }
        }
        if case .found(let record) = try OutgoingRows.record(of: message.transaction, in: snapshot) {
            switch record.phase {
            case .sent(let event): return .sent(event)
            case .uploading(let done, let total): return .running(.measured(done: done, total: total))
            case .queued, .waiting: return .waiting(.forOwner)
            case .sending: return .running(.unmeasured)
            case .blocked, .failed, .withdrawn: return .notSent
            }
        }
        if let nid = try snapshot.query(EventTransactionQuery.byTransaction, message.transaction.rawValue).first,
            case .interned(let event) = try snapshot.identifier(of: nid)
        {
            return .sent(event)
        }
        guard case .found(let kept) = try AgentCommands.payload(of: message.send, in: snapshot) else {
            return .sent(nil)
        }
        switch kept.end {
        case .failed(.preconditionFailed) where message.confinement == .unencryptedRooms: return .withheld
        case .cancelled, .failed: return .notSent
        case .succeeded, .noneRecorded: return .sent(nil)
        }
    }
}

/// Where a first message is (`FirstMessageSends.reading(of:in:)`), as its operation reads it.
package enum FirstMessageReading: Sendable, Equatable {
    /// Sent: its event, or none once the store no longer holds it.
    case sent(EventId?)
    /// Uploading or sending.
    case running(KindProgress)
    /// Queued, or waiting for something that ends by itself.
    case waiting(WaitReasonName)
    /// Held for the user in Fabric.
    case needsUser(NeedsUserReason)
    /// Failed, cancelled or dismissed: it will not be sent.
    case notSent
    /// Confined to unencrypted rooms, and the room is encrypted: it was not sent, and never will be.
    case withheld
}
