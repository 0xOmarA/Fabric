package import FabricAPI
package import FabricCore
internal import FabricJSON
package import FabricStore
package import FabricWork
internal import os

/// `e2ee.requestKey` (EI 1.22, 1.34): asks this account's other devices for one session's key.
///
/// Steps: `freeze` (local) chooses the own devices cross-signed by the current self-signing key (never this
/// device, never another user's) and commits the plaintext `m.room_key_request` with a fresh transaction ID;
/// with nobody to ask the request is cancelled and the intent succeeds. `send` then awaits observation for 10 s:
/// if the key arrives meanwhile (the request row is no longer pending) the intent succeeds without sending;
/// otherwise the frozen request goes out and the row becomes `sent`. A key that arrives after that sends the
/// cancellation (`KeyRequests.fulfil`). Profile `bestEffort`, lane `.independent`.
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
        }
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
        let targets = try OwnTrustedDevices.others(of: device, in: txn)
        guard !targets.isEmpty else {
            try KeyRequestStore.setState(.cancelled, of: payload.session, in: &txn)
            Log.crypto.notice("key request not sent: no other own cross-signed device")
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
        return .awaitObservation(.send, payload.at(.frozen(frozen)))
    }

    /// Sends the frozen request.
    package func runRemote(_ step: RequestKeyStep, _ payload: RequestKeyPayload, trace: TraceID) async throws(RemoteFailure)
        -> ToDeviceDelivery
    {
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
        if try isPending(payload, in: txn) {
            try KeyRequestStore.setState(.sent, of: payload.session, in: &txn)
        }
        return .succeeded
    }

    /// A rejected request ends the intent; the row stays pending until the next undecryptable event of the
    /// session replaces it (`KeyRequests.ensure`).
    package func interpret(_ rejection: ErrorCode, at step: RequestKeyStep) -> RejectionMeaning {
        Log.crypto.notice("key request rejected: \(rejection.rawValue, privacy: .public)")
        return .failure
    }

    /// The arrival wait ended without the key: the request must go out.
    package func verify(_ step: RequestKeyStep, _ payload: RequestKeyPayload, trace: TraceID) async
        -> VerificationOutcome<ToDeviceDelivery>
    {
        .absent
    }

    /// The key arrived (or the request ended) while waiting: nothing needs asking.
    package func isObserved(_ step: RequestKeyStep, _ payload: RequestKeyPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        try isPending(payload, in: snapshot) ? .notYet : .observed
    }

    /// The frozen bytes are resent as they are.
    package func resumption(of step: RequestKeyStep) -> Resumption<RequestKeyStep> {
        .resendCommittedBytes
    }

    /// Whether this intent's request is still pending.
    private func isPending<Source: CryptoStateSource & ~Copyable>(_ payload: RequestKeyPayload, in source: borrowing Source)
        throws(StoreFailure) -> Bool
    {
        guard case .found(let request) = try KeyRequestStore.request(for: payload.session, in: source) else {
            return false
        }
        return request.requestID == payload.requestID && request.state == .pending
    }
}
