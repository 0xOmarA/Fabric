import FabricCore
import FabricStore
import FabricWork
import Foundation
import Synchronization

/// An engine whose `run()` a test started on a task of its own, which no activity counts: for a test that cancels the run
/// from inside a scheduling snapshot (`SnapshotStop`), which `runUntilQuiescent()`'s loop cannot be.
final class RunningEngine: Sendable {
    /// The engine.
    let engine: IntentEngine
    /// The task running it.
    private let task: Task<Void, any Error>

    /// Starts `engine.run()`.
    init(_ engine: IntentEngine) {
        self.engine = engine
        task = Task { try await engine.run() }
    }

    /// Cancels the run without waiting for it to end.
    func cancel() {
        task.cancel()
    }

    /// Cancels the run and waits for it to end.
    func stop() async {
        task.cancel()
        _ = await task.result
    }
}

/// Holds an engine inside one of its scheduling snapshots: the `read`-th time a `SnapshotStopKind`'s start order is
/// read, it tells the test and holds the snapshot until the test releases it, so events and commits queue behind a
/// reconcile in hand at a point the test chose (backbone 3.3, 9.1). Started with `start(_:)`, it also cancels the
/// engine's run at that read, so the cancel lands while the snapshot is in hand. Nothing waits on time: the test awaits
/// the stop as an external wait and the read returns once the test releases it.
final class SnapshotStop: Sendable {
    /// The start-order read that stops.
    private let target: Int
    /// The engine it cancels, and where the stop stands.
    private let state = Mutex(SnapshotStopState.waiting(reads: 0, run: nil, waiter: nil))
    /// Signalled once to end the held snapshot.
    private let gate = DispatchSemaphore(value: 0)

    /// A stop at the `read`-th start-order read (the first unless told otherwise).
    init(atRead read: Int = 1) {
        target = read
    }

    /// The times a start order was read, the stopping read included.
    var reads: Int {
        state.withLock { state in
            switch state {
            case .waiting(let reads, _, _), .stopped(let reads): reads
            }
        }
    }

    /// Starts `engine.run()` and arms the stop to cancel it. The run starts under the stop's lock, so a snapshot that
    /// reaches the stop before this returns waits for the lock and finds the engine armed.
    func start(_ engine: IntentEngine) -> RunningEngine {
        state.withLock { state in
            let running = RunningEngine(engine)
            if case .waiting(let reads, _, let waiter) = state {
                state = .waiting(reads: reads, run: running, waiter: waiter)
            }
            return running
        }
    }

    /// Returns once the stopping read holds its snapshot.
    func stopped() async {
        await ExternalWait.wait(on: "test.snapshotStop") { (resumer: TrackedResumer<Void, Never>) in
            let reached = state.withLock { state in
                switch state {
                case .waiting(let reads, let run, _):
                    state = .waiting(reads: reads, run: run, waiter: resumer)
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

    /// Called by the kind's start order inside a scheduling snapshot: the stopping read cancels the run it was started
    /// with, wakes the test and holds the snapshot until `release()`; every other read only counts.
    func reached() {
        let reach = state.withLock { state -> SnapshotReach in
            switch state {
            case .waiting(let reads, let run, let waiter):
                guard reads + 1 == target else {
                    state = .waiting(reads: reads + 1, run: run, waiter: waiter)
                    return .passing
                }
                run?.cancel()
                state = .stopped(reads: reads + 1)
                return .stopping(waiter)
            case .stopped(let reads):
                state = .stopped(reads: reads + 1)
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
    /// It is the stopping read: wake the test if it waits, then hold the snapshot.
    case stopping(TrackedResumer<Void, Never>?)
    /// Not the stopping read: go on.
    case passing
}

/// Where a `SnapshotStop` stands.
private enum SnapshotStopState {
    /// The stopping read has not come: `reads` start orders were read, `run` is cancelled at the stopping read when the
    /// stop started it, and the test waits for the stop when `waiter` is set.
    case waiting(reads: Int, run: RunningEngine?, waiter: TrackedResumer<Void, Never>?)
    /// The stopping read came; `reads` start orders were read in all.
    case stopped(reads: Int)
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
