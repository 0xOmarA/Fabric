import FabricCore
import FabricStore
import FabricWork
import Foundation
import Synchronization

/// Stops an engine from inside its scheduling snapshot: the first time a `SnapshotStopKind`'s start order is read,
/// it cancels the engine's run, tells the test, and holds the snapshot until the test releases it, so the cancel
/// lands while the reconcile's snapshot read is in hand and the test can commit while the engine waits behind it
/// (backbone 3.3, 9.1). Nothing waits on time: the test awaits the stop as an external wait and the read returns
/// once the test releases it.
final class SnapshotStop: Sendable {
    /// The engine it stops, and where the stop stands.
    private let state = Mutex(SnapshotStopState.unarmed)
    /// Signalled once to end the held snapshot.
    private let gate = DispatchSemaphore(value: 0)

    /// A stop with no engine yet.
    init() {}

    /// The times a start order was read, the stopping read included.
    var reads: Int {
        state.withLock { state in
            switch state {
            case .unarmed, .armed: 0
            case .stopped(let reads, _): reads
            }
        }
    }

    /// Starts `engine.run()` and arms the stop on it. The run starts under the stop's lock, so a snapshot that
    /// reaches the stop before this returns waits for the lock and finds the engine armed.
    func start(_ engine: IntentEngine) -> RunningEngine {
        state.withLock { state in
            let running = RunningEngine(engine)
            state = .armed(running, waiter: nil)
            return running
        }
    }

    /// Returns once a snapshot has cancelled the engine's run.
    func stopped() async {
        await ExternalWait.wait(on: "test.snapshotStop") { (resumer: TrackedResumer<Void, Never>) in
            let reached = state.withLock { state in
                switch state {
                case .unarmed:
                    return false
                case .armed(let running, _):
                    state = .armed(running, waiter: resumer)
                    return false
                case .stopped:
                    return true
                }
            }
            if reached {
                resumer.resume(returning: ())
            }
        }
    }

    /// Ends the held snapshot.
    func release() {
        gate.signal()
    }

    /// Called by the kind's start order inside a scheduling snapshot: the first call cancels the run, wakes the test
    /// and holds the snapshot until `release()`; later calls only count.
    func reached() {
        let reach = state.withLock { state -> SnapshotReach in
            switch state {
            case .unarmed:
                return .passing
            case .armed(let running, let waiter):
                running.cancel()
                state = .stopped(reads: 1, running)
                return .stopping(waiter)
            case .stopped(let reads, let running):
                state = .stopped(reads: reads + 1, running)
                return .passing
            }
        }
        guard case .stopping(let waiter) = reach else {
            return
        }
        waiter?.resume(returning: ())
        gate.wait()
    }
}

/// What one start-order read does at a `SnapshotStop`.
private enum SnapshotReach {
    /// It cancelled the run: wake the test if it waits, then hold the snapshot.
    case stopping(TrackedResumer<Void, Never>?)
    /// The run was not armed or is already cancelled: go on.
    case passing
}

/// Where a `SnapshotStop` stands.
private enum SnapshotStopState {
    /// No engine started yet.
    case unarmed
    /// The engine runs; the test waits for the stop when `waiter` is set.
    case armed(RunningEngine, waiter: TrackedResumer<Void, Never>?)
    /// A snapshot cancelled the run; `reads` start orders were read in all.
    case stopped(reads: Int, RunningEngine)
}

/// `RankedFetchKind`'s steps under another identifier whose start order, read inside the engine's scheduling
/// snapshot, reaches a `SnapshotStop` and then keeps creation order.
struct SnapshotStopKind: IntentKind {
    /// `test.snapshotStop`.
    static let id = IntentKindID("test.snapshotStop")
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
    /// The stop its start order reaches.
    let stop: SnapshotStop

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

    /// Reaches the stop, then creation order.
    func startOrder(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> IntentStartOrder {
        stop.reached()
        return .creation
    }
}
