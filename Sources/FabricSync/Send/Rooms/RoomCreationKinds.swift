package import FabricAPI
package import FabricCore
package import FabricE2EE
internal import FabricJSON
package import FabricStore
package import FabricWork

/// `sync.createRoom` (DC 12.1): creates a room the user composed, verified after an unknown outcome by its
/// idempotency key (BB-A19). Independent of every lane; kept for display after success so the producer can read
/// the room it made.
///
/// ```swift
/// try kinds.register(CreateRoomKind(device: own, sender: coordinator, kinds: kinds))
/// ```
package struct CreateRoomKind: IntentKind {
    /// `sync.createRoom`.
    package static let id = IntentKindID("sync.createRoom")
    /// The user sees it.
    package static let profile = RetryProfile.userVisible
    /// The first step.
    package static let initialStep = RoomCreationStep.create
    /// Nothing waits for the user.
    package static let userParking = UserParking.never
    /// Independent.
    package static let permittedLanes: Set<LaneKind> = [.independent]
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly
    /// Kept so the created room can be read.
    package static let succeededRetention = SucceededRetention.keepForDisplay

    /// The shared steps.
    private let steps: RoomCreationSteps

    /// A kind sending for `device` through `sender`, creating its follow-up intents through `kinds` (the
    /// shared-document edit kinds and `SendRoomEventKind`).
    package init(device: OwnDevice, sender: any RequestSender, kinds: IntentKindRegistry) {
        steps = RoomCreationSteps(device: device, sender: sender, documents: SharedDocumentImport(kinds: kinds), sends: IntentCreator(kinds: kinds))
    }

    /// See `RoomCreationSteps`.
    package func placement(of step: RoomCreationStep) -> StepPlacement { steps.placement(of: step) }

    /// Independent.
    package func lane(for payload: RoomCreationPayload) -> Lane { .independent }

    /// See `RoomCreationSteps`.
    package func runLocal(_ step: RoomCreationStep, _ payload: RoomCreationPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<RoomCreationStep, RoomCreationPayload>
    {
        try steps.runLocal(step, payload, in: &txn)
    }

    /// See `RoomCreationSteps`.
    package func runRemote(_ step: RoomCreationStep, _ payload: RoomCreationPayload, trace: TraceID) async throws(RemoteFailure) -> RoomId {
        try await steps.runRemote(step, payload, trace: trace)
    }

    /// See `RoomCreationSteps`.
    package func record(_ step: RoomCreationStep, _ response: RoomId, _ payload: RoomCreationPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<RoomCreationStep, RoomCreationPayload>
    {
        steps.record(step, response, payload)
    }

    /// A definitive rejection is a failure the user sees.
    package func interpret(_ rejection: ErrorCode, at step: RoomCreationStep) -> RejectionMeaning { .failure }

    /// See `RoomCreationSteps`.
    package func verify(_ step: RoomCreationStep, _ payload: RoomCreationPayload, trace: TraceID) async -> VerificationOutcome<RoomId> {
        await steps.verify(payload, trace: trace)
    }

    /// See `RoomCreationSteps`.
    package func isObserved(_ step: RoomCreationStep, _ payload: RoomCreationPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        try steps.isObserved(payload, in: snapshot)
    }

    /// See `RoomCreationSteps`.
    package func watchedChanges(for step: RoomCreationStep, _ payload: RoomCreationPayload) -> ObservationWatch {
        steps.watchedChanges(payload)
    }

    /// The same request, after the read-back found no room.
    package func resumption(of step: RoomCreationStep) -> Resumption<RoomCreationStep> { .resendCommittedBytes }
}

/// `sync.openDM` (DC 9.5): as `sync.createRoom` for an encrypted trusted private chat with one invited user,
/// plus the `m.direct` edit that lists it (DC 13), and, when EI asked for the chat to verify its user, this
/// device's verification request (EI 1.24).
package struct OpenDMKind: IntentKind {
    /// `sync.openDM`.
    package static let id = IntentKindID("sync.openDM")
    /// The user sees it.
    package static let profile = RetryProfile.userVisible
    /// The first step.
    package static let initialStep = RoomCreationStep.create
    /// Nothing waits for the user.
    package static let userParking = UserParking.never
    /// Independent.
    package static let permittedLanes: Set<LaneKind> = [.independent]
    /// Version 2 adds the purpose `verificationRequest`; version 1 payloads read unchanged, and a build that knows
    /// only version 1 never runs a chat created for a verification without sending its request (backbone 4.2).
    package static let payloadVersions = DeclaredPayloadVersions(oldestReadable: 1, current: 2)
    /// Kept so the created room can be read.
    package static let succeededRetention = SucceededRetention.keepForDisplay

    /// The shared steps.
    private let steps: RoomCreationSteps

    /// A kind sending for `device` through `sender`, creating its follow-up intents through `kinds` (the
    /// shared-document edit kinds and `SendRoomEventKind`).
    package init(device: OwnDevice, sender: any RequestSender, kinds: IntentKindRegistry) {
        steps = RoomCreationSteps(device: device, sender: sender, documents: SharedDocumentImport(kinds: kinds), sends: IntentCreator(kinds: kinds))
    }

    /// The request of a direct chat with `user`: `is_direct`, `trusted_private_chat`, `m.room.encryption` in the
    /// initial state (C86), the user invited.
    static func request(with user: UserId) -> CreateRoomRequest {
        CreateRoomRequest(
            invite: [user],
            initialState: [CreateRoomRequestInitialState(type: "m.room.encryption", stateKey: "", content: JSONObject(members: [JSONObject.Member(key: "algorithm", value: "m.megolm.v1.aes-sha2")]))],
            preset: .trustedPrivateChat, isDirect: true)
    }

    /// See `RoomCreationSteps`.
    package func placement(of step: RoomCreationStep) -> StepPlacement { steps.placement(of: step) }

    /// Independent.
    package func lane(for payload: RoomCreationPayload) -> Lane { .independent }

    /// See `RoomCreationSteps`.
    package func runLocal(_ step: RoomCreationStep, _ payload: RoomCreationPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<RoomCreationStep, RoomCreationPayload>
    {
        try steps.runLocal(step, payload, in: &txn)
    }

    /// See `RoomCreationSteps`.
    package func runRemote(_ step: RoomCreationStep, _ payload: RoomCreationPayload, trace: TraceID) async throws(RemoteFailure) -> RoomId {
        try await steps.runRemote(step, payload, trace: trace)
    }

    /// See `RoomCreationSteps`.
    package func record(_ step: RoomCreationStep, _ response: RoomId, _ payload: RoomCreationPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<RoomCreationStep, RoomCreationPayload>
    {
        steps.record(step, response, payload)
    }

    /// A definitive rejection is a failure the user sees.
    package func interpret(_ rejection: ErrorCode, at step: RoomCreationStep) -> RejectionMeaning { .failure }

    /// See `RoomCreationSteps`.
    package func verify(_ step: RoomCreationStep, _ payload: RoomCreationPayload, trace: TraceID) async -> VerificationOutcome<RoomId> {
        await steps.verify(payload, trace: trace)
    }

    /// See `RoomCreationSteps`.
    package func isObserved(_ step: RoomCreationStep, _ payload: RoomCreationPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        try steps.isObserved(payload, in: snapshot)
    }

    /// See `RoomCreationSteps`.
    package func watchedChanges(for step: RoomCreationStep, _ payload: RoomCreationPayload) -> ObservationWatch {
        steps.watchedChanges(payload)
    }

    /// The same request, after the read-back found no room.
    package func resumption(of step: RoomCreationStep) -> Resumption<RoomCreationStep> { .resendCommittedBytes }
}

/// Imports `CreateRoomCommand`: one independent intent whose request carries a fresh idempotency key.
struct CreateRoomHandler: CommandHandler {
    /// The payload.
    typealias Payload = CreateRoomCommand
    /// Creates the intent; its registry holds `CreateRoomKind`.
    let creator: IntentCreator

    /// Creates the intent.
    func handle(_ command: ImportedCommand<CreateRoomCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        let payload = RoomCreationPayload(request: command.payload.request, purpose: .room)
        _ = try creator.insert(NewIntent<CreateRoomKind>(command: command.context, payload: payload), in: &txn)
    }
}

/// Imports `OpenDMCommand`: one independent intent for the direct chat's creation.
struct OpenDMHandler: CommandHandler {
    /// The payload.
    typealias Payload = OpenDMCommand
    /// Creates the intent; its registry holds `OpenDMKind`.
    let creator: IntentCreator

    /// Creates the intent.
    func handle(_ command: ImportedCommand<OpenDMCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        let user = command.payload.user
        let payload = RoomCreationPayload(request: OpenDMKind.request(with: user), purpose: .direct(user))
        _ = try creator.insert(NewIntent<OpenDMKind>(command: command.context, payload: payload), in: &txn)
    }
}
