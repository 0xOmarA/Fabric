import FabricCore
import FabricStore
import FabricWork
import Synchronization

/// `SendKind` whose definitive failures belong to another owner (`IntentKind.failing`, CR-W7-9), as DC's
/// verification sends belong to EI's flows: the failure is reported to `owner` and the intents it names are
/// discarded with the failed one.
struct OwnedSendKind: IntentKind {
    /// `test.ownedSend`.
    static let id = IntentKindID("test.ownedSend")
    /// As `SendKind`.
    static let profile = SendKind.profile
    /// As `SendKind`.
    static let initialStep = SendKind.initialStep
    /// As `SendKind`.
    static let userParking = SendKind.userParking
    /// As `SendKind`.
    static let permittedLanes = SendKind.permittedLanes
    /// As `SendKind`.
    static let payloadVersions = SendKind.payloadVersions

    /// The steps, as `SendKind` runs them.
    let send: SendKind
    /// Who is told of a failure.
    let owner: FailureOwner

    /// See `SendKind`.
    func placement(of step: SendStep) -> StepPlacement { send.placement(of: step) }

    /// See `SendKind`.
    func lane(for payload: SendPayload) -> Lane { send.lane(for: payload) }

    /// See `SendKind`.
    func runLocal(_ step: SendStep, _ payload: SendPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<SendStep, SendPayload>
    {
        try send.runLocal(step, payload, in: &txn)
    }

    /// See `SendKind`.
    func runRemote(_ step: SendStep, _ payload: SendPayload, trace: TraceID) async throws(RemoteFailure) -> String {
        try await send.runRemote(step, payload, trace: trace)
    }

    /// See `SendKind`.
    func record(_ step: SendStep, _ response: String, _ payload: SendPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<SendStep, SendPayload>
    {
        try send.record(step, response, payload, in: &txn)
    }

    /// See `SendKind`.
    func interpret(_ rejection: ErrorCode, at step: SendStep) -> RejectionMeaning { send.interpret(rejection, at: step) }

    /// See `SendKind`.
    func verify(_ step: SendStep, _ payload: SendPayload, trace: TraceID) async -> VerificationOutcome<String> {
        await send.verify(step, payload, trace: trace)
    }

    /// See `SendKind`.
    func isObserved(_ step: SendStep, _ payload: SendPayload, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> ObservationState
    {
        try send.isObserved(step, payload, in: snapshot)
    }

    /// See `SendKind`.
    func resumption(of step: SendStep) -> Resumption<SendStep> { send.resumption(of: step) }

    /// Tells the owner and hands it the failure, discarding what it named.
    func failing(_ payload: SendPayload, because reason: TerminalReason, in txn: inout WriteTransaction) throws(StoreFailure) -> FailureHandling {
        .handledByOwner(discarding: owner.told(payload.body, reason))
    }
}

/// The owner of `OwnedSendKind`'s failures: the failures it was told of, and the intents it discards with them.
final class FailureOwner: Sendable {
    /// The reports and the discards.
    private let state: Mutex<FailureOwnerState>

    /// An owner that discards `discards` with every failure.
    init(discards: [IntentID]) {
        state = Mutex(FailureOwnerState(discards: discards, reports: []))
    }

    /// The failures told so far, as `body: reason`.
    var reports: [FailureReport] {
        state.withLock { $0.reports }
    }

    /// Records a failure and returns the intents to discard.
    func told(_ body: String, _ reason: TerminalReason) -> [IntentID] {
        state.withLock { state in
            state.reports.append(FailureReport(body: body, reason: reason))
            return state.discards
        }
    }
}

/// One failure an owner was told of.
struct FailureReport: Sendable, Equatable {
    /// The failed send's body.
    let body: String
    /// Why it failed.
    let reason: TerminalReason
}

/// `FailureOwner`'s mutable part.
private struct FailureOwnerState {
    /// The intents discarded with every failure.
    let discards: [IntentID]
    /// The failures told so far.
    var reports: [FailureReport]
}
