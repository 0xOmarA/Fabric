import FabricCore
import FabricJSON
import FabricStore
import FabricWork

/// A room send shaped like DC's `sync.sendRoomEvent` (DC 12.4): `compose` (local), `freeze` (local,
/// `.freezesRequest`: copies the body into the frozen request bytes) and `transmit` (one `PUT` with the
/// transaction ID, resent with the same bytes after any failure).
struct SendKind: IntentKind {
    /// `test.send`.
    static let id = IntentKindID("test.send")
    /// Room sends are user-visible.
    static let profile = RetryProfile.userVisible
    /// The first step.
    static let initialStep = SendStep.compose
    /// It never parks on the user.
    static let userParking = UserParking.never
    /// Room lanes only.
    static let permittedLanes: Set<LaneKind> = [.room]
    /// One payload version.
    static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The server.
    let server: FakeServer

    /// Local, freezing, then remote.
    func placement(of step: SendStep) -> StepPlacement {
        switch step {
        case .compose: .local(.ordinary)
        case .freeze: .local(.freezesRequest)
        case .transmit: .remote(.idempotent, .response)
        }
    }

    /// The room's lane.
    func lane(for payload: SendPayload) -> Lane {
        .serial(.room(payload.room))
    }

    /// `compose` moves on; `freeze` commits the request bytes.
    func runLocal(_ step: SendStep, _ payload: SendPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<SendStep, SendPayload>
    {
        switch step {
        case .compose: .next(.freeze, payload)
        case .freeze: .next(.transmit, payload.frozen())
        case .transmit: .failed(.localFault)
        }
    }

    /// `PUT` exactly the frozen bytes, through the task's `RequestStartGate` as FabricNet starts a request: a gate that
    /// refuses stops it before the server sees it.
    func runRemote(_ step: SendStep, _ payload: SendPayload, trace: TraceID) async throws(RemoteFailure) -> String {
        guard case .bytes(let body) = payload.request else {
            throw .classified(.localFault)
        }
        if let gate = RequestStartGate.current, await !gate() {
            throw .classified(.outcomeUnknown)
        }
        return try await server.send(txnId: payload.txnId.rawValue, body: body)
    }

    /// The event ID proves the effect.
    func record(_ step: SendStep, _ response: String, _ payload: SendPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<SendStep, SendPayload>
    {
        .succeeded
    }

    /// Every rejection is a failure.
    func interpret(_ rejection: ErrorCode, at step: SendStep) -> RejectionMeaning {
        .failure
    }

    /// Sends are verified by their response only.
    func verify(_ step: SendStep, _ payload: SendPayload, trace: TraceID) async -> VerificationOutcome<String> {
        .indeterminate(.localFault)
    }

    /// Sends are not observed.
    func isObserved(_ step: SendStep, _ payload: SendPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// The same bytes and transaction ID again.
    func resumption(of step: SendStep) -> Resumption<SendStep> {
        .resendCommittedBytes
    }
}

/// The steps of `SendKind`.
enum SendStep: String, IntentStep {
    /// Prepare.
    case compose
    /// Freeze the request bytes.
    case freeze
    /// Send them.
    case transmit
}

/// The payload of `SendKind`.
struct SendPayload: IntentPayload {
    /// The room.
    let room: RoomId
    /// The text, editable until frozen.
    let body: String
    /// The transaction ID, generated once at submission.
    let txnId: TransactionId
    /// The frozen request bytes.
    let request: FrozenRequest

    /// A payload from its parts.
    init(room: RoomId, body: String, txnId: TransactionId, request: FrozenRequest = .notFrozen) {
        self.room = room
        self.body = body
        self.txnId = txnId
        self.request = request
    }

    /// The payload with the body frozen into the request bytes.
    func frozen() -> SendPayload {
        SendPayload(room: room, body: body, txnId: txnId, request: .bytes(body))
    }

    /// The payload with another body.
    func edited(_ text: String) -> SendPayload {
        SendPayload(room: room, body: text, txnId: txnId, request: request)
    }

    /// Decodes `{room, body, txnId, frozen?}`.
    init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        body = try json.decode(String.self, at: "body")
        txnId = try json.decode(TransactionId.self, at: "txnId")
        request = try json.decodeIfPresent(String.self, at: "frozen").map(FrozenRequest.bytes) ?? .notFrozen
    }

    /// Encodes `{room, body, txnId, frozen?}`.
    func jsonValue() -> JSONValue {
        switch request {
        case .notFrozen:
            ["room": room.jsonValue(), "body": .string(body), "txnId": txnId.jsonValue()]
        case .bytes(let frozen):
            ["room": room.jsonValue(), "body": .string(body), "txnId": txnId.jsonValue(), "frozen": .string(frozen)]
        }
    }
}

/// Whether request bytes are frozen.
enum FrozenRequest: Sendable, Equatable {
    /// Not yet: the item is freely editable.
    case notFrozen
    /// These bytes, possibly delivered.
    case bytes(String)
}

/// A room creation shaped like DC's `sync.createRoom` (backbone 4.5): one non-idempotent `POST` verified by a
/// read-back of its idempotency key after an unknown outcome.
struct CreateRoomKind: IntentKind {
    /// `test.createRoom`.
    static let id = IntentKindID("test.createRoom")
    /// User-visible.
    static let profile = RetryProfile.userVisible
    /// The one step.
    static let initialStep = CreateRoomStep.create
    /// It never parks on the user.
    static let userParking = UserParking.never
    /// Independent.
    static let permittedLanes: Set<LaneKind> = [.independent]
    /// One payload version.
    static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The server.
    let server: FakeServer

    /// A non-idempotent remote step.
    func placement(of step: CreateRoomStep) -> StepPlacement {
        .remote(.requiresVerification, .response)
    }

    /// Independent.
    func lane(for payload: KeyPayload) -> Lane {
        .independent
    }

    /// No local steps.
    func runLocal(_ step: CreateRoomStep, _ payload: KeyPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<CreateRoomStep, KeyPayload>
    {
        .failed(.localFault)
    }

    /// `POST /createRoom`.
    func runRemote(_ step: CreateRoomStep, _ payload: KeyPayload, trace: TraceID) async throws(RemoteFailure) -> String {
        try await server.createRoom(key: payload.key)
    }

    /// Done.
    func record(_ step: CreateRoomStep, _ response: String, _ payload: KeyPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<CreateRoomStep, KeyPayload>
    {
        .succeeded
    }

    /// Every rejection is a failure.
    func interpret(_ rejection: ErrorCode, at step: CreateRoomStep) -> RejectionMeaning {
        .failure
    }

    /// Finds the room by its key.
    func verify(_ step: CreateRoomStep, _ payload: KeyPayload, trace: TraceID) async -> VerificationOutcome<String> {
        await server.hasRoom(key: payload.key) ? .present(payload.key) : .absent
    }

    /// Not observed.
    func isObserved(_ step: CreateRoomStep, _ payload: KeyPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// Resent after verification.
    func resumption(of step: CreateRoomStep) -> Resumption<CreateRoomStep> {
        .resendCommittedBytes
    }
}

/// The step of `CreateRoomKind`.
enum CreateRoomStep: String, IntentStep {
    /// Create.
    case create
}

/// A kind that parks on the user at its only step, in a room lane (C69: a policy-blocked send parks in order).
struct PolicyKind: IntentKind {
    /// `test.policy`.
    static let id = IntentKindID("test.policy")
    /// User-visible.
    static let profile = RetryProfile.userVisible
    /// The one step.
    static let initialStep = PolicyStep.check
    /// It parks on the user.
    static let userParking = UserParking.mayPark
    /// Room lanes.
    static let permittedLanes: Set<LaneKind> = [.room]
    /// One payload version.
    static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// Local.
    func placement(of step: PolicyStep) -> StepPlacement {
        .local(.ordinary)
    }

    /// The room's lane.
    func lane(for payload: RoomPayload) -> Lane {
        .serial(.room(payload.room))
    }

    /// Parks `blockedByPolicy`.
    func runLocal(_ step: PolicyStep, _ payload: RoomPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<PolicyStep, RoomPayload>
    {
        .park(.blockedByPolicy)
    }

    /// No remote steps.
    func runRemote(_ step: PolicyStep, _ payload: RoomPayload, trace: TraceID) async throws(RemoteFailure) -> String {
        throw .classified(.localFault)
    }

    /// No remote steps.
    func record(_ step: PolicyStep, _ response: String, _ payload: RoomPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<PolicyStep, RoomPayload>
    {
        .failed(.localFault)
    }

    /// Every rejection is a failure.
    func interpret(_ rejection: ErrorCode, at step: PolicyStep) -> RejectionMeaning {
        .failure
    }

    /// No read-back.
    func verify(_ step: PolicyStep, _ payload: RoomPayload, trace: TraceID) async -> VerificationOutcome<String> {
        .indeterminate(.localFault)
    }

    /// Not observed.
    func isObserved(_ step: PolicyStep, _ payload: RoomPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// Not remote.
    func resumption(of step: PolicyStep) -> Resumption<PolicyStep> {
        .resendCommittedBytes
    }
}

/// The step of `PolicyKind`.
enum PolicyStep: String, IntentStep {
    /// The policy check.
    case check
}

/// A kind that may park on the user but declares the automatic identity-gate lane: registration refuses it
/// (lint L13, attack R1-IC-02).
struct ParkingIdentityGateKind: IntentKind {
    /// `test.parkingIdentityGate`.
    static let id = IntentKindID("test.parkingIdentityGate")
    /// Must succeed.
    static let profile = RetryProfile.mustSucceed
    /// The one step.
    static let initialStep = PolicyStep.check
    /// It parks on the user.
    static let userParking = UserParking.mayPark
    /// A user-interactive and an automatic lane.
    static let permittedLanes: Set<LaneKind> = [.accountSecurity, .identityGate]
    /// One payload version.
    static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// Local.
    func placement(of step: PolicyStep) -> StepPlacement {
        .local(.ordinary)
    }

    /// The identity gate.
    func lane(for payload: RoomPayload) -> Lane {
        .serial(.identityGate)
    }

    /// Parks for the user.
    func runLocal(_ step: PolicyStep, _ payload: RoomPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<PolicyStep, RoomPayload>
    {
        .park(.interactiveAuthRequired)
    }

    /// No remote steps.
    func runRemote(_ step: PolicyStep, _ payload: RoomPayload, trace: TraceID) async throws(RemoteFailure) -> String {
        throw .classified(.localFault)
    }

    /// No remote steps.
    func record(_ step: PolicyStep, _ response: String, _ payload: RoomPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<PolicyStep, RoomPayload>
    {
        .failed(.localFault)
    }

    /// Every rejection is a failure.
    func interpret(_ rejection: ErrorCode, at step: PolicyStep) -> RejectionMeaning {
        .failure
    }

    /// No read-back.
    func verify(_ step: PolicyStep, _ payload: RoomPayload, trace: TraceID) async -> VerificationOutcome<String> {
        .indeterminate(.localFault)
    }

    /// Not observed.
    func isObserved(_ step: PolicyStep, _ payload: RoomPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// Not remote.
    func resumption(of step: PolicyStep) -> Resumption<PolicyStep> {
        .resendCommittedBytes
    }
}

/// A payload naming one room.
struct RoomPayload: IntentPayload {
    /// The room.
    let room: RoomId

    /// A payload for a room.
    init(room: RoomId) {
        self.room = room
    }

    /// Decodes `{room}`.
    init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
    }

    /// Encodes `{room}`.
    func jsonValue() -> JSONValue {
        ["room": room.jsonValue()]
    }
}

/// A payload holding one key.
struct KeyPayload: IntentPayload {
    /// The key.
    let key: String

    /// A payload for a key.
    init(key: String) {
        self.key = key
    }

    /// Decodes `{key}`.
    init(json: JSONView) throws(JSONDecodingError) {
        key = try json.decode(String.self, at: "key")
    }

    /// Encodes `{key}`.
    func jsonValue() -> JSONValue {
        ["key": .string(key)]
    }
}
