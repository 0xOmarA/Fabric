import FabricCore
import FabricJSON
import FabricStore
import FabricWork
import Synchronization

/// `SendKind` with a readiness condition a test controls: `awaitReadiness` blocks on a `ReadinessGate` before
/// the freeze and before the transmit, as a send waits for a writable custody mirror (backbone 4.4, attack
/// R3-INTEGRITY-11), and every freeze is counted.
struct GatedSendKind: IntentKind {
    /// `test.gatedSend`.
    static let id = IntentKindID("test.gatedSend")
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

    /// The send whose steps this kind runs.
    let send: SendKind
    /// The readiness condition.
    let gate: ReadinessGate
    /// The freezes that committed or were attempted.
    let freezes: StepCounter

    /// As `SendKind`.
    func placement(of step: SendStep) -> StepPlacement {
        send.placement(of: step)
    }

    /// As `SendKind`.
    func lane(for payload: SendPayload) -> Lane {
        send.lane(for: payload)
    }

    /// As `SendKind`, counting each freeze.
    func runLocal(_ step: SendStep, _ payload: SendPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<SendStep, SendPayload>
    {
        if case .freeze = step {
            freezes.increment()
        }
        return try send.runLocal(step, payload, in: &txn)
    }

    /// As `SendKind`.
    func runRemote(_ step: SendStep, _ payload: SendPayload, trace: TraceID) async throws(RemoteFailure) -> String {
        try await send.runRemote(step, payload, trace: trace)
    }

    /// As `SendKind`.
    func record(_ step: SendStep, _ response: String, _ payload: SendPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<SendStep, SendPayload>
    {
        try send.record(step, response, payload, in: &txn)
    }

    /// As `SendKind`.
    func interpret(_ rejection: ErrorCode, at step: SendStep) -> RejectionMeaning {
        send.interpret(rejection, at: step)
    }

    /// As `SendKind`.
    func verify(_ step: SendStep, _ payload: SendPayload, trace: TraceID) async -> VerificationOutcome<String> {
        await send.verify(step, payload, trace: trace)
    }

    /// As `SendKind`.
    func isObserved(_ step: SendStep, _ payload: SendPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        try send.isObserved(step, payload, in: snapshot)
    }

    /// As `SendKind`.
    func resumption(of step: SendStep) -> Resumption<SendStep> {
        send.resumption(of: step)
    }

    /// Waits for the gate before the freeze and the transmit.
    func awaitReadiness(for step: SendStep, _ payload: SendPayload) async {
        switch step {
        case .freeze, .transmit: await gate.pass()
        case .compose: return
        }
    }
}

/// A readiness condition that holds once a test opens it; until then every caller waits.
final class ReadinessGate: Sendable {
    /// Whether the gate is open, and who waits while it is closed.
    private let state = Mutex(GateState.closed(waiters: []))

    /// The callers waiting now.
    var waiterCount: Int {
        state.withLock { state in
            switch state {
            case .closed(let waiters): waiters.count
            case .open: 0
            }
        }
    }

    /// Returns once the gate is open.
    func pass() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let admitted = state.withLock { state in
                switch state {
                case .open:
                    return true
                case .closed(let waiters):
                    state = .closed(waiters: waiters + [continuation])
                    return false
                }
            }
            if admitted {
                continuation.resume()
            }
        }
    }

    /// Opens the gate for good and releases every waiter.
    func open() {
        let released = state.withLock { state in
            switch state {
            case .open:
                return [CheckedContinuation<Void, Never>]()
            case .closed(let waiters):
                state = .open
                return waiters
            }
        }
        released.forEach { $0.resume() }
    }
}

/// The state of a `ReadinessGate`.
private enum GateState {
    /// Closed, with these callers waiting.
    case closed(waiters: [CheckedContinuation<Void, Never>])
    /// Open.
    case open
}

/// A count a kind's steps bump, read by the test.
final class StepCounter: Sendable {
    /// The count.
    private let count = Mutex(0)

    /// The count now.
    var value: Int {
        count.withLock { $0 }
    }

    /// Adds one.
    func increment() {
        count.withLock { $0 += 1 }
    }
}
