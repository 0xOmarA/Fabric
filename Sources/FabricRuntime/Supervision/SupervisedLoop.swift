package import FabricCore
package import FabricStore
internal import Synchronization

/// A long-running loop owned and restarted by `AccountRuntime` (backbone 6.4, Law 15): the sync engine, the
/// intent engine, the command importer, the presentation reconciler, the deferred-job drain, the ledger's and the
/// verification flows' deadline timers.
///
/// A loop cannot end without a typed `LoopExit`; returning means it was cancelled with its lease. It reports
/// liveness after each unit of progress, which the watchdog compares with the loop's expectation.
///
/// ```swift
/// struct ImportLoop: SupervisedLoop {
///     static let name = LoopName("commandImport")
///     func run(liveness: LivenessReporter) async throws(LoopExit) { ... liveness.progressed() ... }
/// }
/// ```
package protocol SupervisedLoop: Sendable {
    /// Stable name used in logs and health.
    static var name: LoopName { get }
    /// Runs until cancelled or a typed exit; reports liveness after each unit of progress.
    func run(liveness: LivenessReporter) async throws(LoopExit)
}

/// A loop's stable name.
package struct LoopName: Sendable, Hashable {
    /// The name, `.public` in logs.
    package let rawValue: String

    /// A name.
    package init(_ rawValue: String) {
        self.rawValue = rawValue
    }
}

/// Why a supervised loop stopped (backbone 6.4).
package enum LoopExit: Error, Sendable, Equatable {
    /// This process lost ownership; the runtime moves the account to `observing`.
    case ownershipLost
    /// The session ended; work parks and the UI offers sign-in on the same device.
    case sessionEnded
    /// Storage cannot be written; health stays degraded until space is freed or repair runs.
    case storageUnavailable(StoreFailure)
    /// Any other failure: restarted with backoff, logged at `error`, never persisted.
    case failed(FailureClass)
}

extension LoopExit {
    /// The exit a store failure ends a loop with: `fenced` is a lost lease, a storage-health failure is
    /// `storageUnavailable`, anything else is a classified failure that the supervisor restarts.
    package init(_ failure: StoreFailure) {
        if case .fenced = failure {
            self = .ownershipLost
        } else if StorageProblem(failure) != nil {
            self = .storageUnavailable(failure)
        } else {
            self = .failed(failure.failureClass(under: .salvageReadOnly))
        }
    }
}

/// Where a loop reports each unit of progress (a committed transaction, a completed request, received bytes);
/// read by the supervisor and the watchdog. Holds counts only, never instants that outlive the process.
package final class LivenessReporter: Sendable {
    /// The loop it belongs to.
    package let loop: LoopName
    /// Units of progress so far.
    private let units = Mutex(0)
    /// Woken by every unit.
    private let signal = WakeSignal()

    /// A reporter for `loop`.
    package init(loop: LoopName) {
        self.loop = loop
    }

    /// Records one unit of progress.
    package func progressed() {
        units.withLock { $0 = $0 == Int.max ? $0 : $0 + 1 }
        signal.notify()
    }

    /// Units of progress so far.
    package var progress: Int {
        units.withLock { $0 }
    }

    /// Returns once progress beyond `units` was reported, or the calling task is cancelled.
    package func waitForProgress(beyond units: Int) async {
        while !Task.isCancelled {
            let generation = signal.generation
            if progress > units {
                return
            }
            await signal.wait(since: generation)
        }
    }
}
