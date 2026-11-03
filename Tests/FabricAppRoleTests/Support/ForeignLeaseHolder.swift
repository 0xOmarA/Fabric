import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import Synchronization

/// Another process's lease on an account's store, as a frozen agent keeps it (backbone 3.3 "Agent does not yield"): the
/// lock held through a lock file of its own, recorded as the agent's, and never handed back until the test calls
/// `release()`. The app's acquisition then waits on the lock (`store.lock`) and escalates by liveness; the scene's probe
/// confirms no process, so the escalation is refused and the app keeps waiting.
///
/// ```swift
/// let holder = try await scene.holdLeaseAsForeignProcess(of: account.key)
/// holder.release()
/// ```
final class ForeignLeaseHolder: Sendable {
    /// The external wait of an acquisition blocked on the lock: FileLeaseAcquirer's lock wait, which only the test ends
    /// while a foreign holder keeps the lock.
    nonisolated static let lockWait = "store.lock"
    /// The held lease.
    private let holder: LeaseHolder

    /// A holder of `holder`'s lease.
    private init(_ holder: LeaseHolder) {
        self.holder = holder
    }

    /// Takes the lock of `store` as the agent does, at once.
    static func hold(_ store: StoreLocation) async throws -> ForeignLeaseHolder {
        let lease = try await FileLeaseAcquirer(modules: try AccountComposition.accountModules()).acquire(store, as: .agent, wait: .immediate)
        return ForeignLeaseHolder(LeaseHolder(lease))
    }

    /// Lets the lock go, as the holder ending does.
    func release() {
        holder.release()
    }
}

/// The app's holder probe as a test records it: every process it is asked about is one it cannot confirm, so an
/// escalation never signals anything (backbone 3.3, C11), and the pids it was asked about are kept in order.
final class RecordedHolderProbe: HolderProbe {
    /// The pids asked about, in order.
    private let asked = Mutex<[Int32]>([])
    /// The pids sent `SIGTERM`, in order.
    private let terminated = Mutex<[Int32]>([])

    /// A probe asked nothing yet.
    init() {}

    /// The pids the app asked about.
    var identified: [Int32] {
        asked.withLock { $0 }
    }

    /// The pids the app signalled.
    var signalled: [Int32] {
        terminated.withLock { $0 }
    }

    /// Records the question; never confirms the process.
    func identify(pid: Int32) async -> ProbedProcess {
        asked.withLock { $0.append(pid) }
        return .unconfirmed
    }

    /// Records the signal (the app never sends one after `unconfirmed`).
    func terminate(pid: Int32) async {
        terminated.withLock { $0.append(pid) }
    }
}
