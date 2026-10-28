import Synchronization

/// Tasks waiting for a session's queued frames to leave the process (`RelaySession.drained()`): each waits for the
/// release its transport schedules (an XPC send barrier, a write's completion), and every waiter is released when the
/// session ends, so a drop never leaves the pump waiting. The transport's callbacks only release (BB 6.4).
package final class DrainWaiters: Sendable {
    /// The waiting tasks.
    private let state = Mutex(Waiting())

    /// Who waits, and whether the session ended.
    private struct Waiting {
        /// Waiting tasks by number.
        var tasks: [Int: CheckedContinuation<Void, Never>] = [:]
        /// The number of the next waiter.
        var next = 0
        /// Whether the session ended; later waits return at once.
        var ended = false
    }

    /// No waiters yet.
    package init() {}

    /// Suspends until the release handed to `schedule` is called, or the session ends; returns at once after it ended.
    package func wait(_ schedule: (_ release: @escaping @Sendable () -> Void) -> Void) async {
        await withCheckedContinuation { continuation in
            let number: Int? = state.withLock { waiting in
                guard !waiting.ended else {
                    return nil
                }
                let number = waiting.next
                waiting.next += 1
                waiting.tasks[number] = continuation
                return number
            }
            guard let number else {
                continuation.resume()
                return
            }
            schedule { [self] in
                release(number)
            }
        }
    }

    /// Releases every waiter: the session ended.
    package func releaseAll() {
        let tasks: [CheckedContinuation<Void, Never>] = state.withLock { waiting in
            waiting.ended = true
            let tasks = Array(waiting.tasks.values)
            waiting.tasks = [:]
            return tasks
        }
        for task in tasks {
            task.resume()
        }
    }

    /// Releases one waiter, once.
    private func release(_ number: Int) {
        let task = state.withLock { $0.tasks.removeValue(forKey: number) }
        task?.resume()
    }
}
