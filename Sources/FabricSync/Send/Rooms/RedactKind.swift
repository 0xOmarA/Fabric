package import FabricAPI
package import FabricCore
package import FabricE2EE
package import FabricJSON
package import FabricStore
package import FabricWork

/// `sync.redact` (DC 12.1, 12.7): redacts an event on the room's lane, in queue order with the room's sends.
///
/// `prepare` resolves a target that was still an outgoing item when the user redacted it (the intent waited for
/// that item's `record`, `mustSucceedFirst`) and freezes the request: it is a `.freezesRequest` step, so it runs only
/// when the `PUT` can go out at once (the lane's head, a satisfied path), and it writes the row's phase `sending`, which
/// is how the target's pending redaction tells "queued" (offline, or behind the room's other items) from "sending"
/// (DC 12.7, CR-W14-20). `redact` issues `PUT /rooms/{roomId}/redact/{eventId}/{txnId}`, deduplicated by its transaction
/// ID (backbone 4.5). The redaction's own row shows it as outgoing until sync places the redaction event (DC 12.6), which
/// deletes the row in the transaction that redacts the target.
///
/// A redaction that fails for good (the server refused it, for example `403 M_FORBIDDEN` after the power levels
/// changed; the room-send profile gave up; a local fault) never holds the room's lane: `failing` keeps its row with the
/// failed phase as the refusal the window reads (`RedactionRefusals`) and hands the intent back as handled, so it is
/// removed like a cancelled one and the room's later sends go on. Nobody retries a refused redaction; the user asks
/// again, and dismissing the refusal (`CancelOutgoingCommand`) deletes its row.
///
/// A guest may not call `/redact` (DC 9.10): its variant (`RedactionRoute.sendEvent`) sends the redaction as an
/// `m.room.redaction` event through `PUT /rooms/{roomId}/send/m.room.redaction/{txnId}` with `redacts` in the content,
/// which a server advertising v1.18 or later must accept for every room version (EI S13); a guest is offered redaction
/// only on such a server.
///
/// ```swift
/// try kinds.register(RedactKind(device: own, sender: coordinator))
/// ```
package struct RedactKind: IntentKind {
    /// `sync.redact`.
    package static let id = IntentKindID("sync.redact")
    /// The user sees it, on the room's lane with the room's sends: a server that keeps failing is given up on within the
    /// spec's five minutes, as a send is, so a redaction never holds the room's later messages longer than they would
    /// wait for themselves.
    package static let profile = RetryProfile.roomSend
    /// The first step.
    package static let initialStep = RedactStep.prepare
    /// Only the connectivity bound waits for the user: a redaction that waited for a connection for an hour is held.
    package static let userParking = UserParking.mayPark
    /// Held after an hour without a connection, as the room's sends are.
    package static func connectivityBound(on lane: LaneKind) -> ConnectivityBound? {
        ConnectivityBounds.personsAct
    }
    /// The room's lane.
    package static let permittedLanes: Set<LaneKind> = [.room]
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The device the request is sent for.
    private let device: OwnDevice
    /// The request coordinator.
    private let sender: any RequestSender
    /// Which endpoint carries the redaction.
    private let route: RedactionRoute

    /// A full account's kind sending for `device` through `sender`.
    package init(device: OwnDevice, sender: any RequestSender) {
        self.init(device: device, sender: sender, route: .redactEndpoint)
    }

    /// A kind sending along `route`.
    package init(device: OwnDevice, sender: any RequestSender, route: RedactionRoute) {
        self.device = device
        self.sender = sender
        self.route = route
    }

    /// `prepare` is local and freezes the request (it runs only when the `PUT` can go out at once); `redact` is the
    /// idempotent `PUT`.
    package func placement(of step: RedactStep) -> StepPlacement {
        switch step {
        case .prepare: .local(.freezesRequest)
        case .redact: .remote(.idempotent, .response)
        }
    }

    /// The room's lane.
    package func lane(for payload: RedactPayload) -> Lane {
        .serial(.room(payload.room))
    }

    /// Resolves a pending target and shows the redaction `sending`; a target cancelled meanwhile needs no redaction.
    package func runLocal(_ step: RedactStep, _ payload: RedactPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<RedactStep, RedactPayload>
    {
        guard case .prepare = step else {
            return .failed(.localFault)
        }
        switch payload.target {
        case .event:
            try showSending(payload, in: &txn)
            return .next(.redact, payload)
        case .none:
            return .failed(.localFault)
        case .pending(let pending):
            switch try TargetResolution.resolve(pending, in: txn) {
            case .event(let event):
                try OutgoingRows.resolvePendingTargets(of: pending, to: event, room: payload.room, in: &txn)
                try showSending(payload, in: &txn)
                return .next(.redact, payload.targeting(event))
            case .notSentYet:
                return .failed(.localFault)
            case .gone:
                if case .found(let record) = try OutgoingRows.record(of: payload.transaction, in: txn) {
                    try OutgoingRows.delete(record, in: &txn)
                }
                return .succeeded
            }
        }
    }

    /// `PUT /rooms/{roomId}/redact/{eventId}/{txnId}`.
    package func runRemote(_ step: RedactStep, _ payload: RedactPayload, trace: TraceID) async throws(RemoteFailure) -> EventId {
        guard case .redact = step, case .event(let event) = payload.target else {
            throw .classified(.localFault)
        }
        switch route {
        case .redactEndpoint:
            let received: Received<RedactEventResponse>
            do {
                received = try await sender.send(
                    RedactEvent(roomId: payload.room, eventId: event, txnId: payload.transaction, request: RedactEventRequest(reason: payload.reason.text)),
                    scope: device.scope, options: SendOptions(trace: trace))
            } catch {
                throw RemoteFailure(error)
            }
            guard let redaction = received.value.eventId else {
                throw .classified(.protocolViolation)
            }
            return redaction
        case .sendEvent:
            guard let type = try? EventType("m.room.redaction") else {
                throw .classified(.localFault)
            }
            var content = JSONObject(members: [JSONObject.Member(key: "redacts", value: .string(event.rawValue))])
            if let reason = payload.reason.text {
                content["reason"] = .string(reason)
            }
            do {
                return try await sender.send(
                    SendMessage(roomId: payload.room, eventType: type, txnId: payload.transaction, content: content), scope: device.scope,
                    options: SendOptions(trace: trace)
                ).value.eventId
            } catch {
                throw RemoteFailure(error)
            }
        }
    }

    /// The row shows the redaction as sent until sync places it.
    package func record(_ step: RedactStep, _ response: EventId, _ payload: RedactPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<RedactStep, RedactPayload>
    {
        let nid = try txn.intern(payload.room)
        let eventNid = try txn.intern(response, receivedIn: nid).nid
        try txn.execute(EventTransactionInsert.link, Parameters(payload.transaction.rawValue, eventNid, [UInt8]?.none), effect: .bookkeeping)
        guard case .found(let record) = try OutgoingRows.record(of: payload.transaction, in: txn) else {
            return .succeeded
        }
        if try OutgoingReconciliation.isStored(eventNid, in: txn) {
            try OutgoingRows.delete(record, in: &txn)
        } else {
            try OutgoingRows.setPhase(.sent(response), of: record, in: &txn)
        }
        return .succeeded
    }

    /// A definitive rejection is a failure the user sees.
    package func interpret(_ rejection: ErrorCode, at step: RedactStep) -> RejectionMeaning {
        .failure
    }

    /// A refused, given-up or faulted redaction leaves the room's lane at once (CR-W14-20): its row keeps the failure as
    /// the refusal the window reports ("This message couldn't be removed."), the target's pending redaction ends in this
    /// transaction, and the intent is removed as handled, so the room's later sends proceed.
    package func failing(_ payload: RedactPayload, because reason: TerminalReason, in txn: inout WriteTransaction) throws(StoreFailure)
        -> FailureHandling
    {
        if case .found(let record) = try OutgoingRows.record(of: payload.transaction, in: txn) {
            try OutgoingRows.setPhase(.failed(.of(reason)), of: record, in: &txn)
        }
        return .handledByOwner(discarding: [])
    }

    /// Never asked: the response proves the effect.
    package func verify(_ step: RedactStep, _ payload: RedactPayload, trace: TraceID) async -> VerificationOutcome<EventId> {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: RedactStep, _ payload: RedactPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// The same bytes and transaction ID again.
    package func resumption(of step: RedactStep) -> Resumption<RedactStep> {
        .resendCommittedBytes
    }

    /// Writes the row's phase `sending`: the request is about to go out.
    private func showSending(_ payload: RedactPayload, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .found(let record) = try OutgoingRows.record(of: payload.transaction, in: txn) else {
            return
        }
        try OutgoingRows.setPhase(.sending, of: record, in: &txn)
    }
}

/// The steps of `sync.redact`.
package enum RedactStep: String, IntentStep {
    /// Resolves a pending target.
    case prepare
    /// The `PUT`.
    case redact
}

/// The persisted state of one `sync.redact`.
///
/// JSON form `{"room", "txn", "target", "reason"}`.
package struct RedactPayload: IntentPayload {
    /// The room.
    package let room: RoomId
    /// The `txnId` of the `PUT` and the row's identity.
    package let transaction: TransactionId
    /// The event, or the pending item it waits for.
    package let target: SendTarget
    /// The reason.
    package let reason: StatedReason

    /// A payload from its parts.
    package init(room: RoomId, transaction: TransactionId, target: SendTarget, reason: StatedReason) {
        self.room = room
        self.transaction = transaction
        self.target = target
        self.reason = reason
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        transaction = try json.decode(TransactionId.self, at: "txn")
        target = try json.decode(SendTarget.self, at: "target")
        reason = try json.decode(StatedReason.self, at: "reason")
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        ["room": room.jsonValue(), "txn": transaction.jsonValue(), "target": target.jsonValue(), "reason": reason.jsonValue()]
    }

    /// The same redaction of a resolved event.
    func targeting(_ event: EventId) -> RedactPayload {
        RedactPayload(room: room, transaction: transaction, target: .event(event), reason: reason)
    }
}

/// Which endpoint carries a redaction (DC 12.1, 9.10).
package enum RedactionRoute: Sendable, Equatable {
    /// `PUT /rooms/{roomId}/redact/{eventId}/{txnId}`: a full account.
    case redactEndpoint
    /// `PUT /rooms/{roomId}/send/m.room.redaction/{txnId}` with `redacts` (v1.18, EI S13): a guest.
    case sendEvent
}
