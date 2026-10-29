import Synchronization

/// Whether a task under test has returned, set from that task and read by the test after `settle()` or an `advance`:
/// a tracked task that has not returned by then is parked at a wait, so an unset flag is an exact "still waiting".
final class ReturnFlag: Sendable {
    /// Set once the task returned.
    private let marked = Mutex(false)

    /// Not returned yet.
    init() {}

    /// Whether the task returned.
    var isMarked: Bool {
        marked.withLock { $0 }
    }

    /// Records that the task returned.
    func mark() {
        marked.withLock { $0 = true }
    }
}
