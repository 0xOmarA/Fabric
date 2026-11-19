package import FabricAPI
package import FabricCore
internal import FabricJSON
package import FabricStore
package import FabricWork
internal import os

/// `e2ee.requestKey` (EI 1.22, 1.34): asks this account's other devices for one session's key.
///
/// Steps: `freeze` (local) chooses the own devices this Mac trusts (`OwnTrustedDevices`; never this
/// device, never another user's) and commits the plaintext `m.room_key_request` with a fresh transaction ID;
/// with nobody to ask, or when this device is no longer verified (nobody would answer it), the request is
/// cancelled and the intent succeeds. `send` then awaits observation for 10 s:
/// if the key arrives meanwhile (the request row is no longer pending) the intent succeeds without sending;
/// otherwise the frozen request goes out and the row becomes `sent`. A session with a message of a conversation on
/// screen (`undecryptable.priority` focused) is asked at once, without that wait (`KeyRequestStore.shown`). `answer` then awaits the key for
/// `answerWait`, while the window says the key is being asked for (`KeyRequestStore.asking`); when nobody answered by
/// then the intent lets go of the request, which stays sent, so a device that answers later is still heard and its
/// rows show their own reason again. A key that arrives after the send sends the cancellation
/// (`KeyRequests.fulfil`). Every wait is re-checked by the decryption changes of the session's room, which every write
/// of the request row marks. Profile `bestEffort`, lane `.independent`.
///
/// ```swift
/// try kinds.register(RequestKeyKind(device: own, sender: coordinator, custody: mirror))
/// ```
package struct RequestKeyKind: IntentKind {
    /// `e2ee.requestKey`.
    package static let id = IntentKindID("e2ee.requestKey")
    /// A request that never goes out costs only the key it might have brought.
    package static let profile = RetryProfile.bestEffort
    /// The first step.
    package static let initialStep = RequestKeyStep.freeze
    /// It never waits for the user.
    package static let userParking = UserParking.never
    /// Independent (EI 1.34).
    package static let permittedLanes: Set<LaneKind> = [.independent]
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly
    /// How long the key may take to arrive by itself before anyone is asked (EI 1.22).
    package static let arrivalWait = Duration.seconds(10)
    /// How long the window says the key is being asked for after the request went out (EI 1.22): an own device that is
    /// online answers within seconds of its next sync, so two minutes covers a slow sync with room to spare; a device
    /// that is closed or asleep answers only once it is opened, which may be hours, and for that long the row's own
    /// reason says more than "asking" would.
    package static let answerWait = Duration.seconds(120)

    /// The asking device.
    private let device: OwnDevice
    /// The request coordinator.
    private let sender: any RequestSender
    /// The custody gate (plaintext requests carry no outbound crypto, so they never wait on it).
    private let custody: any OutboundCustody

    /// A kind asking from `device` through `sender`.
    package init(device: OwnDevice, sender: any RequestSender, custody: any OutboundCustody) {
        self.device = device
        self.sender = sender
        self.custody = custody
    }

    /// `freeze` is local; `send` waits for the key by observation, then sends.
    package func placement(of step: RequestKeyStep) -> StepPlacement {
        switch step {
        case .freeze: .local(.ordinary)
        case .send: .remote(.idempotent, .observation(deadline: Self.arrivalWait))
        case .answer: .remote(.idempotent, .observation(deadline: Self.answerWait))
        }
    }

    /// The waits end on a change of the request row, which marks the decryption of the session's waiting events in its
    /// room; nothing else can end them, so no other commit re-checks them.
    package func watchedChanges(for step: RequestKeyStep, _ payload: RequestKeyPayload) -> ObservationWatch {
        .changes([WatchedChange(kind: .decryption, scope: .room(payload.room))])
    }

    /// Independent of every other intent.
    package func lane(for payload: RequestKeyPayload) -> Lane {
        .independent
    }

    /// Chooses the devices to ask and freezes the request.
    package func runLocal(_ step: RequestKeyStep, _ payload: RequestKeyPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<RequestKeyStep, RequestKeyPayload>
    {
        guard case .freeze = step else {
            return .failed(.localFault)
        }
        if case .frozen = payload.stage {
            return .awaitObservation(.send, payload)
        }
        guard try isPending(payload, in: txn) else {
            return .succeeded
        }
        let targets = try KeyReRequests.thisDeviceSigned(device, in: txn) ? try OwnTrustedDevices.others(of: device, in: txn) : []
        guard !targets.isEmpty else {
            try KeyRequestStore.setState(.cancelled, of: payload.session, in: &txn)
            Log.crypto.notice("key request not sent: this device is not cross-signed or no other own device is")
            return .succeeded
        }
        let content: JSONValue = [
            "action": "request", "requesting_device_id": device.device.jsonValue(), "request_id": .string(payload.requestID),
            "body": [
                "algorithm": "m.megolm.v1.aes-sha2", "room_id": payload.room.jsonValue(), "session_id": payload.session.jsonValue(),
            ],
        ]
        let devices = JSONObject(members: targets.map { JSONObject.Member(key: JSONKey($0.rawValue), value: content) })
        let frozen = FrozenToDevice(
            eventType: try KeyRequests.eventType(), transaction: TransactionId.generate(),
            body: ["messages": [JSONKey(device.user.rawValue): .object(devices)]], output: .noOutboundOutput)
        // A message of a conversation on screen does not wait for its key to arrive by itself: the person is looking at
        // it, and history scrolled into view has no key on its way (the owner's report of 2026-11-17).
        if try KeyRequestStore.shown(payload.session, in: txn) {
            return .next(.send, payload.at(.frozen(frozen)))
        }
        return .awaitObservation(.send, payload.at(.frozen(frozen)))
    }

    /// Sends the frozen request; `answer` sends nothing (its wait ended unanswered, which `record` writes down).
    package func runRemote(_ step: RequestKeyStep, _ payload: RequestKeyPayload, trace: TraceID) async throws(RemoteFailure)
        -> ToDeviceDelivery
    {
        if case .answer = step {
            return ToDeviceDelivery()
        }
        guard case .send = step, case .frozen(let frozen) = payload.stage else {
            throw .classified(.localFault)
        }
        try await ToDeviceDelivery.send(frozen, from: device, sender: sender, custody: custody, trace: trace)
        return ToDeviceDelivery()
    }

    /// Records the request as sent. A key that arrived in the moment between the end of the wait and the send
    /// leaves the row fulfilled: the request is then no longer outstanding, so any forward it brings is ignored.
    package func record(
        _ step: RequestKeyStep, _ response: ToDeviceDelivery, _ payload: RequestKeyPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<RequestKeyStep, RequestKeyPayload> {
        switch step {
        case .freeze:
            return .failed(.localFault)
        case .send:
            guard try isPending(payload, in: txn) else {
                return .succeeded
            }
            try KeyRequestStore.setState(.sent, of: payload.session, in: &txn)
            return .awaitObservation(.answer, payload)
        case .answer:
            try KeyRequestStore.stopAsking(payload.session, requestID: payload.requestID, in: &txn)
            return .succeeded
        }
    }

    /// A rejected request ends the intent; the row stays pending until the next undecryptable event of the
    /// session replaces it (`KeyRequests.ensure`).
    package func interpret(_ rejection: ErrorCode, at step: RequestKeyStep) -> RejectionMeaning {
        Log.crypto.notice("key request rejected: \(rejection.rawValue, privacy: .public)")
        return .failure
    }

    /// The arrival wait ended without the key: the request must go out; the answer wait ended without one: the intent
    /// lets go of the request.
    package func verify(_ step: RequestKeyStep, _ payload: RequestKeyPayload, trace: TraceID) async
        -> VerificationOutcome<ToDeviceDelivery>
    {
        .absent
    }

    /// Before the send, the key arrived (or the request ended) while waiting: nothing needs asking. After it, the key
    /// arrived, or the request was cancelled or replaced: nothing is awaited any more.
    package func isObserved(_ step: RequestKeyStep, _ payload: RequestKeyPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        switch step {
        case .freeze, .send: try isPending(payload, in: snapshot) ? .notYet : .observed
        case .answer: try isSent(payload, in: snapshot) ? .notYet : .observed
        }
    }

    /// A request that cannot go out ends unanswered, so a later undecryptable event of the session asks again and the
    /// window stops saying it is being asked for; the failed intent stays for the record.
    package func failing(_ payload: RequestKeyPayload, because reason: TerminalReason, in txn: inout WriteTransaction)
        throws(StoreFailure) -> FailureHandling
    {
        if try isPending(payload, in: txn) {
            try KeyRequestStore.setState(.cancelled, of: payload.session, in: &txn)
        } else {
            try KeyRequestStore.stopAsking(payload.session, requestID: payload.requestID, in: &txn)
        }
        return .awaitsUser
    }

    /// The frozen bytes are resent as they are.
    package func resumption(of step: RequestKeyStep) -> Resumption<RequestKeyStep> {
        .resendCommittedBytes
    }

    /// Whether this intent's request is still pending.
    private func isPending<Source: CryptoStateSource & ~Copyable>(_ payload: RequestKeyPayload, in source: borrowing Source)
        throws(StoreFailure) -> Bool
    {
        try isIn(.pending, payload, in: source)
    }

    /// Whether this intent's request went out and is still unanswered.
    private func isSent<Source: CryptoStateSource & ~Copyable>(_ payload: RequestKeyPayload, in source: borrowing Source)
        throws(StoreFailure) -> Bool
    {
        try isIn(.sent, payload, in: source)
    }

    /// Whether the session's request is still this intent's and in `state`.
    private func isIn<Source: CryptoStateSource & ~Copyable>(
        _ state: RequestState, _ payload: RequestKeyPayload, in source: borrowing Source
    ) throws(StoreFailure) -> Bool {
        guard case .found(let request) = try KeyRequestStore.request(for: payload.session, in: source) else {
            return false
        }
        return request.requestID == payload.requestID && request.state == state
    }
}
