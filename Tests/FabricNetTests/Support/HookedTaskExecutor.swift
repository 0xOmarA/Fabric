import Dispatch
import Synchronization

/// A task executor that runs one armed action inside the next `enqueue`, then hands the job to a serial queue.
///
/// A task preferring it and suspended on a stream (the board's `TrackedStream`) is enqueued here from inside the `yield` that wakes
/// it, on the publishing thread, while the publisher still holds whatever it held around the yield. An armed
/// action that cancels another follower therefore runs that follower's `onTermination` at exactly the moment
/// the two-thread deadlock needs, which turns a lock-order race into a deterministic single-thread re-entry.
///
/// That holds only for a task that has finished suspending: a continuation resumed while its task is still on its way
/// to the suspension continues without an enqueue. A caller therefore waits until the task parked (its activity is
/// quiescent) and then for `drained()`, which runs behind the job that parked it.
final class HookedTaskExecutor: TaskExecutor {
    /// Runs the jobs, one at a time, so `drained()` can wait behind them.
    private let queue = DispatchQueue(label: "fabric.test.hooked-task-executor")
    /// The action the next `enqueue` runs, if one is armed.
    private let armed = Mutex<(@Sendable () -> Void)?>(nil)

    /// Runs the armed action, if any, then queues `job`.
    func enqueue(_ job: consuming ExecutorJob) {
        let action = armed.withLock { armed in
            defer { armed = nil }
            return armed
        }
        action?()
        let executor: any TaskExecutor = queue
        executor.enqueue(job)
    }

    /// Arms `action` for the next `enqueue`.
    func onNextEnqueue(_ action: @escaping @Sendable () -> Void) {
        armed.withLock { $0 = action }
    }

    /// Returns once every job queued so far has run, so tasks started earlier are suspended again.
    func drained() async {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }
}
