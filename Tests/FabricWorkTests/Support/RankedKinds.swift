import FabricCore
import FabricStore
import FabricWork
import Synchronization

/// An independent kind whose urgency lives outside its intent rows, as `sync.notificationGapFill`'s lives in PN's
/// work rows (DC 7.4): its one idempotent remote step creates a room keyed by the payload, so the fake server's
/// room list shows the order the engine started the intents in, and its start order is whatever the test put on
/// the board.
struct RankedFetchKind: IntentKind {
    /// `test.rankedFetch`.
    static let id = IntentKindID("test.rankedFetch")
    /// Must succeed, like a gap fill.
    static let profile = RetryProfile.mustSucceed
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
    /// The ranking the kind reports.
    let board: RankingBoard

    /// An idempotent remote step confirmed by its response.
    func placement(of step: CreateRoomStep) -> StepPlacement {
        .remote(.idempotent, .response)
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

    /// Creates the payload's room.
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

    /// Never asked: the step is idempotent and confirmed by its response.
    func verify(_ step: CreateRoomStep, _ payload: KeyPayload, trace: TraceID) async -> VerificationOutcome<String> {
        .absent
    }

    /// Not observed.
    func isObserved(_ step: CreateRoomStep, _ payload: KeyPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// Resent.
    func resumption(of step: CreateRoomStep) -> Resumption<CreateRoomStep> {
        .resendCommittedBytes
    }

    /// The board's ranking.
    func startOrder(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> IntentStartOrder {
        board.order
    }
}

/// `RankedFetchKind`'s steps under another identifier, with the engine's own creation order (the default
/// `startOrder(in:)`): another kind whose intents compete for the same independent slots.
struct UnrankedFetchKind: IntentKind {
    /// `test.unrankedFetch`.
    static let id = IntentKindID("test.unrankedFetch")
    /// Must succeed.
    static let profile = RetryProfile.mustSucceed
    /// The one step.
    static let initialStep = CreateRoomStep.create
    /// It never parks on the user.
    static let userParking = UserParking.never
    /// Independent.
    static let permittedLanes: Set<LaneKind> = [.independent]
    /// One payload version.
    static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The kind whose steps this one runs.
    let fetch: RankedFetchKind

    /// As `RankedFetchKind`.
    func placement(of step: CreateRoomStep) -> StepPlacement {
        fetch.placement(of: step)
    }

    /// As `RankedFetchKind`.
    func lane(for payload: KeyPayload) -> Lane {
        fetch.lane(for: payload)
    }

    /// As `RankedFetchKind`.
    func runLocal(_ step: CreateRoomStep, _ payload: KeyPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<CreateRoomStep, KeyPayload>
    {
        try fetch.runLocal(step, payload, in: &txn)
    }

    /// As `RankedFetchKind`.
    func runRemote(_ step: CreateRoomStep, _ payload: KeyPayload, trace: TraceID) async throws(RemoteFailure) -> String {
        try await fetch.runRemote(step, payload, trace: trace)
    }

    /// As `RankedFetchKind`.
    func record(_ step: CreateRoomStep, _ response: String, _ payload: KeyPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<CreateRoomStep, KeyPayload>
    {
        try fetch.record(step, response, payload, in: &txn)
    }

    /// As `RankedFetchKind`.
    func interpret(_ rejection: ErrorCode, at step: CreateRoomStep) -> RejectionMeaning {
        fetch.interpret(rejection, at: step)
    }

    /// As `RankedFetchKind`.
    func verify(_ step: CreateRoomStep, _ payload: KeyPayload, trace: TraceID) async -> VerificationOutcome<String> {
        await fetch.verify(step, payload, trace: trace)
    }

    /// As `RankedFetchKind`.
    func isObserved(_ step: CreateRoomStep, _ payload: KeyPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        try fetch.isObserved(step, payload, in: snapshot)
    }

    /// As `RankedFetchKind`.
    func resumption(of step: CreateRoomStep) -> Resumption<CreateRoomStep> {
        fetch.resumption(of: step)
    }
}

/// The start order a `RankedFetchKind` reports, set by the test.
final class RankingBoard: Sendable {
    /// The order.
    private let current = Mutex(IntentStartOrder.creation)

    /// A board reporting creation order.
    init() {}

    /// The order now.
    var order: IntentStartOrder {
        current.withLock { $0 }
    }

    /// Ranks `intents`, most urgent first.
    func rank(_ intents: [IntentID]) {
        current.withLock { $0 = .ranked(intents) }
    }
}
