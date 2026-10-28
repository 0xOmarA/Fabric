import FabricCore
internal import Synchronization

/// Tasks waiting until a count reaches the number each one asks for: the event-driven "wait until the code under test
/// got here" of the test doubles (a clock's sleepers, a double's calls, a gate's arrivals; docs/TESTING.md 2).
///
/// A bounded run of `Task.yield()` gives up on a busy machine and lets a test read a count before the code under test
/// reached it, and a deadline makes the outcome depend on the machine. A waiter here is resumed by the change that
/// makes its count, however long that takes, so it never returns early and never times out. The wait is a tracked wait
/// (`TrackedContinuation`): a tracked task waiting here is idle, so a manual clock's `settle()` does not wait for it.
///
/// The owner states every change of its count here: `increment()` for a count that only grows, `update(to:)` (inside
/// the owner's own critical section that changed the count, so two changes are never stated out of order) for one that
/// also falls.
///
/// ```swift
/// let calls = CountWaiters()
/// func record() { calls.increment() }
/// func untilCalls(_ count: Int) async { await calls.wait(atLeast: count) }
/// ```
package final class CountWaiters: Sendable {
    /// The count and the waiters.
    private let state: Mutex<CountWaitersState>

    /// Waiters over a count that starts at `initial`.
    package init(initial: Int) {
        state = Mutex(CountWaitersState(count: initial))
    }

    /// Waiters over a count that starts at zero.
    package convenience init() {
        self.init(initial: 0)
    }

    /// The count now.
    package var count: Int {
        state.withLock { $0.count }
    }

    /// Waiters parked now: a finished test leaves none behind.
    package var waiterCount: Int {
        state.withLock { $0.waiters.count }
    }

    /// Adds `amount` to the count, resumes the waiters it satisfies and returns the new count.
    @discardableResult
    package func increment(by amount: Int = 1) -> Int {
        let (count, reached) = state.withLock { state in
            state.count += amount
            return (state.count, state.takeReached())
        }
        reached.forEach { $0.resume(returning: .reached) }
        return count
    }

    /// Sets the count and resumes the waiters it satisfies. Call it inside the critical section that changed the
    /// owner's count, so the counts stated here follow the owner's order.
    package func update(to count: Int) {
        let reached = state.withLock { state in
            state.count = count
            return state.takeReached()
        }
        reached.forEach { $0.resume(returning: .reached) }
    }

    /// Returns `.reached` once the count is at least `target` (at once when it already is), or `.cancelled` when the
    /// calling task is cancelled first.
    @discardableResult
    package func wait(atLeast target: Int) async -> CountWait {
        let ticket = state.withLock { state in
            state.lastTicket += 1
            return state.lastTicket
        }
        return await withTaskCancellationHandler {
            await TrackedContinuation.wait { (resumer: TrackedResumer<CountWait, Never>) in
                let now = state.withLock { state -> CountWait? in
                    if state.count >= target {
                        return .reached
                    }
                    if Task.isCancelled {
                        return .cancelled
                    }
                    state.waiters[ticket] = CountWaiter(target: target, resumer: resumer)
                    return nil
                }
                if let now {
                    resumer.resume(returning: now)
                }
            }
        } onCancel: {
            let waiter = state.withLock { $0.waiters.removeValue(forKey: ticket) }
            waiter?.resumer.resume(returning: .cancelled)
        }
    }
}

/// How a `CountWaiters.wait(atLeast:)` ended.
package enum CountWait: Sendable, Equatable {
    /// The count reached the target.
    case reached
    /// The waiting task was cancelled first.
    case cancelled
}

/// The count and its parked waiters.
private struct CountWaitersState {
    /// The owner's count as last stated.
    var count: Int
    /// Parked waiters by ticket.
    var waiters: [Int: CountWaiter] = [:]
    /// The last ticket handed out.
    var lastTicket = 0

    /// Removes and returns the resumers of the waiters the count satisfies, oldest first.
    mutating func takeReached() -> [TrackedResumer<CountWait, Never>] {
        let reached = waiters.filter { $0.value.target <= count }.sorted { $0.key < $1.key }
        reached.forEach { waiters.removeValue(forKey: $0.key) }
        return reached.map(\.value.resumer)
    }
}

/// One parked waiter.
private struct CountWaiter {
    /// The count it waits for.
    let target: Int
    /// Ends its wait.
    let resumer: TrackedResumer<CountWait, Never>
}
