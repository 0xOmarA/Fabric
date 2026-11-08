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
/// engine's run at that read, so the cancel lands while the snapshot is in hand. A test can also wait for an earlier
/// read to pass (`passed(reads:)`), so it acts only once the engine has read a snapshot that must not see the act.
/// Nothing waits on time: the test awaits the stop as an external wait and the read returns once the test releases it.
final class SnapshotStop: Sendable {
    /// The start-order read that stops.
    private let target: Int
    /// The engine it cancels, where the stop stands, and the tests waiting for a read to pass.
    private let state = Mutex(SnapshotStopState())
    /// Signalled once to end the held snapshot.
    private let gate = DispatchSemaphore(value: 0)

    /// A stop at the `read`-th start-order read (the first unless told otherwise).
    init(atRead read: Int = 1) {
        target = read
    }

    /// The times a start order was read, the stopping read included.
    var reads: Int {
        state.withLock { $0.reads }
    }

    /// Starts `engine.run()` and arms the stop to cancel it. The run starts under the stop's lock, so a snapshot that
    /// reaches the stop before this returns waits for the lock and finds the engine armed.
    func start(_ engine: IntentEngine) -> RunningEngine {
        state.withLock { state in
            let running = RunningEngine(engine)
            if case .waiting(_, let waiter) = state.progress {
                state.progress = .waiting(run: running, waiter: waiter)
            }
            return running
        }
    }

    /// Returns once the stopping read holds its snapshot.
    func stopped() async {
        await ExternalWait.wait(on: "test.snapshotStop") { (resumer: TrackedResumer<Void, Never>) in
            let reached = state.withLock { state in
                switch state.progress {
                case .waiting(let run, _):
                    state.progress = .waiting(run: run, waiter: resumer)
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

    /// Returns once `count` start orders were read. A read before the stopping one returns its snapshot before the
    /// engine decides anything from that snapshot, so this tells the test which snapshot is in hand, not that the
    /// reconcile that read it has finished.
    func passed(reads count: Int) async {
        await ExternalWait.wait(on: "test.snapshotStop.read") { (resumer: TrackedResumer<Void, Never>) in
            let passed = state.withLock { state in
                guard state.reads < count else {
                    return true
                }
                state.readWaiters.append(ReadWaiter(reads: count, resumer: resumer))
                return false
            }
            if passed {
                resumer.resume(returning: ())
            }
        }
    }

    /// Ends the held snapshot.
    func release() {
        gate.signal()
    }

    /// Called by the kind's start order inside a scheduling snapshot: the stopping read cancels the run it was started
    /// with, wakes the test and holds the snapshot until `release()`; every other read only counts. Either way it
    /// wakes the tests waiting for this many reads.
    func reached() {
        let reach = state.withLock { state -> SnapshotReach in
            state.reads += 1
            let reads = state.reads
            let due = state.readWaiters.filter { $0.reads <= reads }.map(\.resumer)
            state.readWaiters.removeAll { $0.reads <= reads }
            guard case .waiting(let run, let waiter) = state.progress, reads == target else {
                return SnapshotReach(readers: due, stopping: .passing)
            }
            run?.cancel()
            state.progress = .stopped
            return SnapshotReach(readers: due, stopping: .stopping(waiter))
        }
        reach.readers.forEach { $0.resume(returning: ()) }
        guard case .stopping(let waiter) = reach.stopping else {
            return
        }
        waiter?.resume(returning: ())
        gate.wait()
    }
}

/// What one start-order read does at a `SnapshotStop`.
private struct SnapshotReach {
    /// The tests waiting for this many reads, to wake.
    let readers: [TrackedResumer<Void, Never>]
    /// Whether this read holds its snapshot.
    let stopping: SnapshotHold
}

/// Whether one start-order read holds its snapshot.
private enum SnapshotHold {
    /// It is the stopping read: wake the test if it waits, then hold the snapshot.
    case stopping(TrackedResumer<Void, Never>?)
    /// Not the stopping read: go on.
    case passing
}

/// Where a `SnapshotStop` stands.
private struct SnapshotStopState {
    /// The start orders read so far.
    var reads = 0
    /// Whether the stopping read has come.
    var progress = SnapshotStopProgress.waiting(run: nil, waiter: nil)
    /// Tests waiting for a number of reads.
    var readWaiters: [ReadWaiter] = []
}

/// Whether a `SnapshotStop`'s stopping read has come.
private enum SnapshotStopProgress {
    /// It has not come: `run` is cancelled at the stopping read when the stop started it, and the test waits for the
    /// stop when `waiter` is set.
    case waiting(run: RunningEngine?, waiter: TrackedResumer<Void, Never>?)
    /// The stopping read came.
    case stopped
}

/// A test waiting until a `SnapshotStop` has seen a number of start-order reads.
private struct ReadWaiter {
    /// The reads it waits for.
    let reads: Int
    /// Wakes it.
    let resumer: TrackedResumer<Void, Never>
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
