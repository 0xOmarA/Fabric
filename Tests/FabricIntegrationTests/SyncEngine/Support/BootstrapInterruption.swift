import FabricCore
import FabricStore
import FabricSync
import FabricTestHarness
import Synchronization

/// Interrupting a bootstrap job at a chosen point, as a kill would (C82), on real signals only: the job starts
/// behind a gate that opens once the test holds its task, a chunk request is black-holed by the proxy, and a unit's
/// commit is reported synchronously by the job itself, so every point lands exactly where it is named whatever the
/// machine's load.
enum BootstrapInterruption {
    /// Where the job is interrupted.
    enum Point: CaseIterable, Sendable, Equatable {
        /// Before its first commit: the task is cancelled before the job runs at all.
        case beforeAnyCommit
        /// While its chunk request is at the server: the proxy swallows the request.
        case requestInFlight
        /// Once the first unit of its chunk committed.
        case afterFirstUnit
        /// Once the second unit of its chunk committed.
        case afterSecondUnit
        /// Once the third unit of its chunk committed.
        case afterThirdUnit

        /// What an interruption at this point leaves: a cancelled job, the units it committed, and whether it
        /// committed anything at all.
        var expected: Interruption {
            switch self {
            case .beforeAnyCommit: Interruption(ending: .cancelled, units: 0, wrote: .nothing)
            case .requestInFlight: Interruption(ending: .cancelled, units: 0, wrote: .something)
            case .afterFirstUnit: Interruption(ending: .cancelled, units: 1, wrote: .something)
            case .afterSecondUnit: Interruption(ending: .cancelled, units: 2, wrote: .something)
            case .afterThirdUnit: Interruption(ending: .cancelled, units: 3, wrote: .something)
            }
        }

        /// The unit commit after which the job's task is cancelled.
        var unitLimit: UnitLimit {
            switch self {
            case .beforeAnyCommit, .requestInFlight: .never
            case .afterFirstUnit: .after(1)
            case .afterSecondUnit: .after(2)
            case .afterThirdUnit: .after(3)
            }
        }
    }

    /// Runs a fresh job and cancels its task at `point`, returning what the interruption left.
    static func run(_ owner: EngineOwner, at point: Point, fixture: EngineFixture) async throws -> Interruption {
        let cancel = CancelAfterUnits(point.unitLimit)
        let job = BootstrapJob(parts: owner.parts(observer: cancel), stop: SyncStopSwitch())
        let gate = AsyncStream.makeStream(of: Void.self)
        let commitBefore = try await owner.readers.read { _ throws(StoreFailure) in () }.version.commitSeq
        let task = Task { () async throws -> BootstrapReport in
            var opened = gate.stream.makeAsyncIterator()
            _ = await opened.next()
            return try await job.drain()
        }
        cancel.arm(task)
        switch point {
        case .beforeAnyCommit:
            task.cancel()
            gate.continuation.finish()
        case .requestInFlight:
            let swallowed = try await fixture.net.proxy.pending().blackHoles
            try await fixture.net.proxy.addRule(ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .absent), .blackHole, times: 1)
            gate.continuation.finish()
            try await eventually("the chunk request is swallowed at the server", timeout: .seconds(60)) {
                try await fixture.net.proxy.pending().blackHoles == swallowed + 1
            }
            task.cancel()
        case .afterFirstUnit, .afterSecondUnit, .afterThirdUnit:
            gate.continuation.finish()
        }
        let result = await task.result
        let commitAfter = try await owner.readers.read { _ throws(StoreFailure) in () }.version.commitSeq
        return Interruption(ending: JobEnding(result), units: cancel.units, wrote: commitAfter == commitBefore ? .nothing : .something)
    }
}

/// What one interrupted job left.
struct Interruption: Sendable, Equatable {
    /// How the job ended.
    let ending: JobEnding
    /// The units of its chunk it committed.
    let units: Int
    /// Whether it committed anything.
    let wrote: JobWrites
}

/// How a job's drain ended.
enum JobEnding: Sendable, Equatable {
    /// It threw `.cancelled`.
    case cancelled
    /// It returned a report.
    case finished
    /// It threw anything else.
    case failed

    /// The ending of a drain that produced `result`.
    init(_ result: Result<BootstrapReport, any Error>) {
        switch result {
        case .success:
            self = .finished
        case .failure(let error):
            guard let failure = error as? SyncEngineFailure, case .cancelled = failure else {
                self = .failed
                return
            }
            self = .cancelled
        }
    }
}

/// Whether a job committed anything.
enum JobWrites: Sendable, Equatable {
    /// No commit.
    case nothing
    /// At least one commit.
    case something
}

/// After how many unit commits a job's task is cancelled.
enum UnitLimit: Sendable, Equatable {
    /// Never.
    case never
    /// Once this many units committed.
    case after(Int)
}

/// Counts a bootstrap job's unit commits, which the job reports synchronously after each commit, and cancels the
/// job's task at its limit: the job checks its cancellation before the next unit, so it stops after exactly that
/// many units, as a process killed right after that commit would.
final class CancelAfterUnits: SyncObserver {
    /// The limit.
    private let limit: UnitLimit
    /// The units so far and the task to cancel.
    private let state = Mutex(CancelState())

    /// A counter cancelling at `limit`.
    init(_ limit: UnitLimit) {
        self.limit = limit
    }

    /// Holds the job's task; the job must not start before this.
    func arm(_ task: Task<BootstrapReport, any Error>) {
        state.withLock { $0.task = task }
    }

    /// The units committed so far.
    var units: Int {
        state.withLock { $0.units }
    }

    /// Ignored.
    func activity(_ activity: SyncActivity) {}

    /// Counts a unit's commit and cancels the task when the count reaches the limit.
    func progressed(_ progress: SyncProgress) {
        guard case .segmentCommitted = progress else {
            return
        }
        let limit = self.limit
        let reached = state.withLock { state -> Task<BootstrapReport, any Error>? in
            state.units += 1
            guard case .after(let units) = limit, state.units == units else {
                return nil
            }
            return state.task
        }
        reached?.cancel()
    }

    /// Ignored.
    func health(_ health: SyncHealth) {}

    /// Ignored.
    func freshness(_ freshness: StreamFreshness) {}
}

/// The counter's mutable state.
private struct CancelState {
    /// Units committed.
    var units = 0
    /// The job's task, once armed.
    var task: Task<BootstrapReport, any Error>?
}

/// Whether a bootstrap job's drain returned, for tests that stop waiting once it did.
final class JobCompletion: Sendable {
    /// Whether the drain returned.
    private let done = Mutex(false)

    /// Not yet returned.
    init() {}

    /// Records that the drain returned.
    func markFinished() {
        done.withLock { $0 = true }
    }

    /// Whether the drain returned.
    var isFinished: Bool {
        done.withLock { $0 }
    }
}
