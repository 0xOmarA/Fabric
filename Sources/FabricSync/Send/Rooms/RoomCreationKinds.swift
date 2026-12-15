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
    package static let initialStep = RoomCreationStep.prepare
    /// Only the hour without a connection waits for the user: a conversation made offline (with its invitations and its
    /// first message to someone new) that waited an hour is held, never made by itself (DESIGN 3.12.3).
    package static let userParking = UserParking.mayPark
    /// Held after an hour without a connection, as the person's messages are.
    package static func connectivityBound(on lane: LaneKind) -> ConnectivityBound? {
        ConnectivityBounds.personsAct
    }
    /// Independent.
    package static let permittedLanes: Set<LaneKind> = [.independent]
    /// Version 2 adds the purpose `inSpace` (CR-W12-98); version 1 payloads read unchanged, and a build that knows only
    /// version 1 never runs a creation inside a space without placing the room there (backbone 4.2).
    /// Version 3 starts at `prepare`. Older records still resume at their stored step.
    package static let payloadVersions = DeclaredPayloadVersions(oldestReadable: 1, current: 3)
    /// Kept so the created room can be read.
    package static let succeededRetention = SucceededRetention.keepForDisplay

    /// The shared steps.
    private let steps: RoomCreationSteps

    /// A kind sending for `device` through `sender`, creating its follow-up intents through `kinds` (the
    /// shared-document edit kinds and `SendRoomEventKind`), and taking the identity server credentials of a room created
    /// with addresses from `identity`.
    package init(device: OwnDevice, sender: any RequestSender, kinds: IntentKindRegistry, identity: IdentityReach = .notComposed) {
        steps = RoomCreationSteps(
            device: device, sender: sender, documents: SharedDocumentImport(kinds: kinds), sends: IntentCreator(kinds: kinds), identity: identity)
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
///
/// A chat created for a verification is EI's internal work with no echo and no form: when it fails for good (the
/// server refuses the invite, the user does not exist), nobody could see, retry or cancel it, so `failing` hands
/// the failure to EI as an unsent request (CR-W7-10) instead of leaving the user waiting for a flow.
package struct OpenDMKind: IntentKind {
    /// `sync.openDM`.
    package static let id = IntentKindID("sync.openDM")
    /// The user sees it.
    package static let profile = RetryProfile.userVisible
    /// The first step.
    package static let initialStep = RoomCreationStep.prepare
    /// Only the hour without a connection waits for the user: a conversation made offline (with its invitations and its
    /// first message to someone new) that waited an hour is held, never made by itself (DESIGN 3.12.3).
    package static let userParking = UserParking.mayPark
    /// Held after an hour without a connection, as the person's messages are.
    package static func connectivityBound(on lane: LaneKind) -> ConnectivityBound? {
        ConnectivityBounds.personsAct
    }
    /// Independent.
    package static let permittedLanes: Set<LaneKind> = [.independent]
    /// Version 2 adds the purpose `verificationRequest` and version 3 the first message (agent access 15.8); older
    /// payloads read unchanged, and a build that knows only an older version never runs a chat created for a
    /// verification without sending its request, or one created with a first message without sending it (backbone 4.2).
    /// Version 5 starts at `prepare`. Older records still resume at their stored step.
    package static let payloadVersions = DeclaredPayloadVersions(oldestReadable: 1, current: 5)
    /// Kept so the created room can be read.
    package static let succeededRetention = SucceededRetention.keepForDisplay

    /// The shared steps.
    private let steps: RoomCreationSteps
    /// EI's flows, told when a chat created for a verification request cannot be made.
    private let verification: VerificationService

    /// A kind sending for `device` through `sender`, creating its follow-up intents through `kinds` (the
    /// shared-document edit kinds and `SendRoomEventKind`), and handing a verification chat's failure to
    /// `verification`.
    package init(device: OwnDevice, sender: any RequestSender, kinds: IntentKindRegistry, verification: VerificationService) {
        steps = RoomCreationSteps(
            device: device, sender: sender, documents: SharedDocumentImport(kinds: kinds), sends: IntentCreator(kinds: kinds), identity: .notComposed)
        self.verification = verification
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

    /// A definitive rejection is a failure: the user's to see for a chat they opened, EI's for one created for a
    /// verification (`failing`).
    package func interpret(_ rejection: ErrorCode, at step: RoomCreationStep) -> RejectionMeaning { .failure }

    /// A chat the user opened waits for their retry or cancel (C54). A chat created for a verification request has
    /// no echo or form to offer them, so its failure goes to EI, which records the request as a failed flow with
    /// its user (`recordUnsentInRoomRequest`, E7, CR-W7-10). The request was never queued: the settle step queues
    /// it in the transaction that leaves the intent awaiting the local observation of the join, which has no
    /// deadline and never fails. A chat created but not settled is named; one never created is not.
    package func failing(_ payload: RoomCreationPayload, because reason: TerminalReason, in txn: inout WriteTransaction)
        throws(StoreFailure) -> FailureHandling
    {
        switch payload.purpose {
        case .room, .roomInSpace, .direct:
            return .awaitsUser
        case .verificationRequest(let user, _):
            let chat: UnsentRequestChat =
                switch payload.stage {
                case .requested: .notCreated
                case .created(let room): .room(room)
                }
            try verification.recordUnsentInRoomRequest(to: user, chat: chat, reason: reason, in: &txn)
            return .handledByOwner(discarding: [])
        }
    }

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

/// Imports `CreateRoomCommand`: one independent intent whose request carries a fresh idempotency key, and whose purpose
/// names the space a room created inside one goes to.
struct CreateRoomHandler: CommandHandler {
    /// The payload.
    typealias Payload = CreateRoomCommand
    /// Creates the intent; its registry holds `CreateRoomKind`.
    let creator: IntentCreator

    /// Creates the intent.
    func handle(_ command: ImportedCommand<CreateRoomCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        let purpose: RoomCreationPurpose =
            switch command.payload.place {
            case .standalone: .room
            case .inSpace(let space): .roomInSpace(space)
            }
        let payload = RoomCreationPayload(
            request: command.payload.request, thirdParty: command.payload.thirdParty, purpose: purpose, firstMessage: command.payload.firstMessage)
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
        let payload = RoomCreationPayload(
            request: OpenDMKind.request(with: user), purpose: .direct(user), firstMessage: command.payload.firstMessage,
            checksInvitee: command.payload.checksPerson)
        _ = try creator.insert(NewIntent<OpenDMKind>(command: command.context, payload: payload), in: &txn)
    }
}
