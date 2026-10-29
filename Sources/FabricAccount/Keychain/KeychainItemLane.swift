internal import FabricCore
internal import Foundation
internal import Synchronization

/// The serial queue of blocking calls on one Keychain item, run on a thread of its own (EI 1.6, K2; backbone
/// 6.1: Keychain calls run on the custodian's dedicated thread, never on the cooperative pool or the main
/// thread).
///
/// Calls on one item run one after another, so a read-modify-write such as the watermark mirror never
/// interleaves with another call on that item, and a dialog blocked on one item never stacks a second thread
/// or a second dialog for it. Different items have different lanes: a dialog for one account's key never
/// delays another account's. The thread starts when work arrives and ends when the queue is empty.
final class KeychainItemLane: Sendable {
    /// The pending jobs and whether a thread is draining them.
    private let state = Mutex(LaneState())
    /// The thread name, for diagnostics.
    private let threadName: String

    /// A lane whose thread carries `threadName`.
    init(threadName: String) {
        self.threadName = threadName
    }

    /// Queues `job` behind the item's earlier calls, starting the lane's thread if none runs. The job runs in the
    /// caller's crash scope (`CrashPoints.bound`, debug builds only), which a task-local value does not carry onto the
    /// lane's thread: a Keychain double then sees the caller's crash-world incarnation and drops the calls of a dead
    /// one (DC 20.3, CR-W13-32).
    func enqueue(_ job: @escaping @Sendable () -> Void) {
        let bound = CrashPoints.bound(job)
        let startThread = state.withLock { state -> Bool in
            state.jobs.append(bound)
            switch state.drainer {
            case .running:
                return false
            case .idle:
                state.drainer = .running
                return true
            }
        }
        guard startThread else {
            return
        }
        let thread = Thread { [self] in drain() }
        thread.name = threadName
        thread.start()
    }

    /// Runs queued jobs in order until the queue is empty, then lets the thread end.
    private func drain() {
        while let job = nextJob() {
            job()
        }
    }

    /// The next job, or `nil` after marking the lane idle when none is left.
    private func nextJob() -> (@Sendable () -> Void)? {
        state.withLock { state in
            guard !state.jobs.isEmpty else {
                state.drainer = .idle
                return nil
            }
            return state.jobs.removeFirst()
        }
    }
}

/// The queue of one lane.
private struct LaneState {
    /// Jobs not yet started, in arrival order.
    var jobs: [@Sendable () -> Void] = []
    /// Whether a thread is draining the queue.
    var drainer = Drainer.idle
}

/// Whether a lane has a thread.
private enum Drainer {
    /// No thread; the next job starts one.
    case idle
    /// A thread drains the queue.
    case running
}
