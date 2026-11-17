package import FabricAPI
package import FabricCore
package import FabricE2EE
package import FabricJSON
package import FabricStore
package import FabricWork

/// `sync.setState` (DC 12.1): one `PUT /rooms/{roomId}/state/{type}/{key}` on the room's lane, confirmed when the
/// store shows the event it returned (`observation(10 s)`), else by reading the key back (C50).
///
/// The `PUT` replaces one key with the same content however often it is repeated, so a lost response is simply
/// resent (backbone 4.5).
///
/// ```swift
/// try kinds.register(SetStateKind(device: own, sender: coordinator))
/// ```
package struct SetStateKind: IntentKind {
    /// `sync.setState`.
    package static let id = IntentKindID("sync.setState")
    /// The user sees it.
    package static let profile = RetryProfile.userVisible
    /// The only step.
    package static let initialStep = SetStateStep.put
    /// Only the hour without a connection waits for the user: an act made offline that waited an hour is held, never
    /// done by itself (audit row 14, DESIGN 3.12.3).
    package static let userParking = UserParking.mayPark
    /// Held after an hour without a connection, as the person's messages are; a change of the room's encryption too, on
    /// no lane.
    package static func connectivityBound(on lane: LaneKind) -> ConnectivityBound? {
        ConnectivityBounds.personsAct
    }
    /// The room's lane; a change of the room's encryption runs on no lane at all (`lane(for:)`).
    package static let permittedLanes: Set<LaneKind> = [.room, .independent]
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The device the request is sent for.
    private let device: OwnDevice
    /// The request coordinator.
    private let sender: any RequestSender

    /// A kind sending for `device` through `sender`.
    package init(device: OwnDevice, sender: any RequestSender) {
        self.device = device
        self.sender = sender
    }

    /// One idempotent `PUT`, observed in the store.
    package func placement(of step: SetStateStep) -> StepPlacement {
        .remote(.idempotent, .observation(deadline: .seconds(10)))
    }

    /// The room's lane, except for a change of the room's encryption, which runs at once, on no lane (DC 9.4; the lead's
    /// decision of 2026-11-17): from the press nothing of the room may leave in clear, so its messages wait for the change,
    /// and a change queued behind them would wait for them in turn (a message whose file went up before the press and whose
    /// event the last check then refused waited for a change that waited for it). A failed change does not hold the
    /// room's lane; the hold the press recorded does.
    package func lane(for payload: SetStatePayload) -> Lane {
        Self.changesEncryption(payload.command) ? .independent : .serial(.room(payload.command.room))
    }

    /// Whether `command` writes the room's `m.room.encryption`.
    package static func changesEncryption(_ command: SetStateCommand) -> Bool {
        command.eventType.rawValue == StateTypes.encryption && command.stateKey.rawValue.isEmpty
    }

    /// An agent's change is taken off the room's lane when it fails for good (`AgentCommandFailures`), so the room's
    /// later sends never wait behind it; the user's own change waits for the user (C54).
    ///
    /// A change of the room's encryption the server refused for want of the right (`M_FORBIDDEN`) ends the hold its press
    /// recorded: the person cannot turn encryption on, nothing about the room changed, and the messages it held go as they
    /// would have gone in a room that stays unencrypted (the lead's decision of 2026-11-17).
    package func failing(_ payload: SetStatePayload, because reason: TerminalReason, in txn: inout WriteTransaction) throws(StoreFailure)
        -> FailureHandling
    {
        let command = payload.command
        if Self.changesEncryption(command), RoomKindDefaults.refused(reason), case .interned(let nid) = try txn.lookup(command.room) {
            try ExpectedEncryption.releaseTurnedOnHere(command.room, nid: nid, in: &txn)
        }
        return try AgentCommandFailures.handling(in: txn)
    }

    /// No local step.
    package func runLocal(_ step: SetStateStep, _ payload: SetStatePayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<SetStateStep, SetStatePayload>
    {
        .failed(.localFault)
    }

    /// `PUT /rooms/{roomId}/state/{eventType}/{stateKey}`.
    package func runRemote(_ step: SetStateStep, _ payload: SetStatePayload, trace: TraceID) async throws(RemoteFailure) -> EventId {
        let command = payload.command
        do {
            return try await sender.send(
                SetRoomStateWithKey(roomId: command.room, eventType: command.eventType, stateKey: command.stateKey, content: command.content),
                scope: device.scope, options: SendOptions(trace: trace)
            ).value.eventId
        } catch {
            throw RemoteFailure(error)
        }
    }

    /// Waits for the returned event in the store.
    package func record(_ step: SetStateStep, _ response: EventId, _ payload: SetStatePayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<SetStateStep, SetStatePayload>
    {
        .awaitObservation(.put, SetStatePayload(command: payload.command, sent: .event(response)))
    }

    /// A definitive rejection is a failure the user sees.
    package func interpret(_ rejection: ErrorCode, at step: SetStateStep) -> RejectionMeaning {
        .failure
    }

    /// Reads the key back: present when it holds the content Fabric wrote.
    package func verify(_ step: SetStateStep, _ payload: SetStatePayload, trace: TraceID) async -> VerificationOutcome<EventId> {
        let command = payload.command
        let received: Received<JSONValue>
        do {
            received = try await sender.read(
                GetRoomStateWithKey(roomId: command.room, eventType: command.eventType, stateKey: command.stateKey, format: nil),
                scope: device.scope, options: ReadOptions(base: SendOptions(trace: trace)))
        } catch .rejected(_, status: 404) {
            return .absent
        } catch {
            return .indeterminate(error.failureClass ?? .outcomeUnknown)
        }
        guard let served = try? CanonicalJSON.encode(received.value), let written = try? CanonicalJSON.encode(.object(command.content)),
            served == written, case .event(let event) = payload.sent
        else {
            return .absent
        }
        return .present(event)
    }

    /// Observed once the event the `PUT` returned is stored.
    package func isObserved(_ step: SetStateStep, _ payload: SetStatePayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        guard case .event(let event) = payload.sent, case .interned(let reference) = try snapshot.lookup(event),
            try !snapshot.query(StoredEventProbe.byNid, reference.nid).isEmpty
        else {
            return .notYet
        }
        return .observed
    }

    /// The same value again.
    package func resumption(of step: SetStateStep) -> Resumption<SetStateStep> {
        .resendCommittedBytes
    }

    /// Room state of the room re-checks the observation.
    package func watchedChanges(for step: SetStateStep, _ payload: SetStatePayload) -> ObservationWatch {
        .changes([WatchedChange(kind: .roomState, scope: .room(payload.command.room)), WatchedChange(kind: .timeline, scope: .room(payload.command.room))])
    }
}

/// The steps of `sync.setState`.
package enum SetStateStep: String, IntentStep {
    /// The `PUT`.
    case put
}

/// The persisted state of one `sync.setState`: the command, and the event the `PUT` returned once it answered.
///
/// JSON form `{"command", "sent": null | event id}`.
package struct SetStatePayload: IntentPayload {
    /// What to write.
    package let command: SetStateCommand
    /// The event the server returned.
    package let sent: SentState

    /// A payload from its parts.
    package init(command: SetStateCommand, sent: SentState) {
        self.command = command
        self.sent = sent
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        command = try json.decode(SetStateCommand.self, at: "command")
        sent = try SendText.nullable(EventId.self, at: "sent", of: json).map(SentState.event) ?? .notYet
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        let sent: JSONValue =
            switch self.sent {
            case .notYet: .null
            case .event(let event): event.jsonValue()
            }
        return ["command": command.jsonValue(), "sent": sent]
    }
}

/// Whether a state `PUT` was answered.
package enum SentState: Sendable, Hashable {
    /// Not yet.
    case notYet
    /// With this event.
    case event(EventId)
}

/// Imports `SetStateCommand`: one intent on the room's lane.
struct SetStateHandler: CommandHandler {
    /// The payload.
    typealias Payload = SetStateCommand
    /// Creates the intent; its registry holds `SetStateKind`.
    let creator: IntentCreator

    /// Creates the intent. A change of the room's `m.room.encryption` also makes the room expected encrypted in this
    /// transaction (DC 9.4, `ExpectedEncryption`): from the press on, every send into the room, on its own lane or a call's,
    /// waits for the encryption event or is encrypted, and the last check refuses clear bytes for it, whether or not the
    /// server has the change or has echoed it. A change that fails leaves the room held: nothing is sent into it in clear,
    /// and its sends wait until the change is tried again and lands, or end not sent at their bound.
    func handle(_ command: ImportedCommand<SetStateCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        let change = command.payload
        _ = try creator.insert(NewIntent<SetStateKind>(command: command.context, payload: SetStatePayload(command: change, sent: .notYet)), in: &txn)
        if SetStateKind.changesEncryption(change) {
            try ExpectedEncryption.expect(change.room, nid: try txn.intern(change.room), source: .turnedOnHere, invitees: [], in: &txn)
        }
    }
}
