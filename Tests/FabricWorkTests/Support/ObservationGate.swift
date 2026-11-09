import FabricCore
import FabricStore
import FabricWork
import Foundation
import Synchronization

/// Holds the first observation check of a `HeldCheckJoinKind` inside its snapshot, so a test commits the awaited effect
/// while that check is in flight and its snapshot predates the commit (DC 5.4). The check tells the test once it holds
/// its snapshot and stays there until `release()`; the engine's scheduling snapshot tells the test once it shows the
/// effect, so the test releases the check only after the engine has read the commit's changes. Nothing waits on time:
/// the test awaits each fact as an external wait.
final class ObservationGate: Sendable {
    /// The checks so far, and the tests waiting for the held check and for a scheduling snapshot with the effect.
    private let state = Mutex(ObservationGateState())
    /// Signalled once to end the held check.
    private let gate = DispatchSemaphore(value: 0)
    /// The effect (`TestEffects`) whose commit the test awaits the engine's reading of.
    let effect: String

    /// An open gate whose first check will hold, watching scheduling snapshots for `effect`.
    init(effect: String) {
        self.effect = effect
    }

    /// The observation checks the kind answered so far, the held one included.
    var checks: Int {
        state.withLock { $0.checks }
    }

    /// Returns once the first check holds its snapshot.
    func checkHeld() async {
        await ExternalWait.wait(on: "test.observationGate.check") { (resumer: TrackedResumer<Void, Never>) in
            let held = state.withLock { state -> Bool in
                guard state.checks > 0 else {
                    state.checkWaiter = resumer
                    return false
                }
                return true
            }
            if held {
                resumer.resume(returning: ())
            }
        }
    }

    /// Returns once a scheduling snapshot of the engine showed the effect.
    func reconciledWithEffect() async {
        await ExternalWait.wait(on: "test.observationGate.effect") { (resumer: TrackedResumer<Void, Never>) in
            let seen = state.withLock { state -> Bool in
                guard state.effectSeen else {
                    state.effectWaiter = resumer
                    return false
                }
                return true
            }
            if seen {
                resumer.resume(returning: ())
            }
        }
    }

    /// Ends the held check.
    func release() {
        gate.signal()
    }

    /// Called by the kind's `isObserved` inside a check's snapshot: the first check wakes the test and holds the
    /// snapshot until `release()`; every later one only counts.
    func checking() {
        let waiter = state.withLock { state -> CheckHold in
            state.checks += 1
            guard state.checks == 1 else {
                return .passing
            }
            defer { state.checkWaiter = nil }
            return .holding(state.checkWaiter)
        }
        guard case .holding(let resumer) = waiter else {
            return
        }
        resumer?.resume(returning: ())
        gate.wait()
    }

    /// Called by the kind's start order inside a scheduling snapshot: the first one that shows the effect wakes the test.
    func scheduled(showingEffect shows: Bool) {
        guard shows else {
            return
        }
        let waiter = state.withLock { state -> TrackedResumer<Void, Never>? in
            guard !state.effectSeen else {
                return nil
            }
            state.effectSeen = true
            defer { state.effectWaiter = nil }
            return state.effectWaiter
        }
        waiter?.resume(returning: ())
    }
}

/// Where an `ObservationGate` stands.
private struct ObservationGateState {
    /// The checks so far.
    var checks = 0
    /// The test waiting for the held check.
    var checkWaiter: TrackedResumer<Void, Never>?
    /// Whether a scheduling snapshot showed the effect.
    var effectSeen = false
    /// The test waiting for that snapshot.
    var effectWaiter: TrackedResumer<Void, Never>?
}

/// Whether one check holds at an `ObservationGate`.
private enum CheckHold {
    /// The first check: wake the test if it waits, then hold the snapshot.
    case holding(TrackedResumer<Void, Never>?)
    /// A later check: go on.
    case passing
}

/// `JoinKind`'s join under another identifier whose observation checks pass an `ObservationGate` (the first one holds
/// its snapshot) and whose start order, read in the engine's scheduling snapshot, tells the gate when that snapshot
/// shows the join's effect.
struct HeldCheckJoinKind: IntentKind {
    /// `test.heldCheckJoin`.
    static let id = IntentKindID("test.heldCheckJoin")
    /// As `JoinKind`.
    static let profile = JoinKind.profile
    /// As `JoinKind`.
    static let initialStep = JoinKind.initialStep
    /// As `JoinKind`.
    static let userParking = JoinKind.userParking
    /// As `JoinKind`.
    static let permittedLanes = JoinKind.permittedLanes
    /// As `JoinKind`.
    static let payloadVersions = JoinKind.payloadVersions

    /// The kind whose join this one runs.
    let join: JoinKind
    /// The gate its checks and start orders reach.
    let gate: ObservationGate

    /// As `JoinKind`.
    func placement(of step: JoinStep) -> StepPlacement {
        join.placement(of: step)
    }

    /// As `JoinKind`.
    func lane(for payload: RoomPayload) -> Lane {
        join.lane(for: payload)
    }

    /// As `JoinKind`.
    func runLocal(_ step: JoinStep, _ payload: RoomPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<JoinStep, RoomPayload>
    {
        try join.runLocal(step, payload, in: &txn)
    }

    /// As `JoinKind`.
    func runRemote(_ step: JoinStep, _ payload: RoomPayload, trace: TraceID) async throws(RemoteFailure) -> String {
        try await join.runRemote(step, payload, trace: trace)
    }

    /// As `JoinKind`.
    func record(_ step: JoinStep, _ response: String, _ payload: RoomPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<JoinStep, RoomPayload>
    {
        try join.record(step, response, payload, in: &txn)
    }

    /// As `JoinKind`.
    func interpret(_ rejection: ErrorCode, at step: JoinStep) -> RejectionMeaning {
        join.interpret(rejection, at: step)
    }

    /// As `JoinKind`.
    func verify(_ step: JoinStep, _ payload: RoomPayload, trace: TraceID) async -> VerificationOutcome<String> {
        await join.verify(step, payload, trace: trace)
    }

    /// Passes the gate (the first check holds its snapshot there), then answers as `JoinKind` from the same snapshot.
    func isObserved(_ step: JoinStep, _ payload: RoomPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        gate.checking()
        return try join.isObserved(step, payload, in: snapshot)
    }

    /// As `JoinKind`.
    func watchedChanges(for step: JoinStep, _ payload: RoomPayload) -> ObservationWatch {
        join.watchedChanges(for: step, payload)
    }

    /// As `JoinKind`.
    func resumption(of step: JoinStep) -> Resumption<JoinStep> {
        join.resumption(of: step)
    }

    /// Tells the gate whether the scheduling snapshot shows the gate's effect, then creation order.
    func startOrder(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> IntentStartOrder {
        gate.scheduled(showingEffect: try snapshot.query(EffectQuery.count, gate.effect).first == 1)
        return .creation
    }
}
