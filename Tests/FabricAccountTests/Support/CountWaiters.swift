/// Tasks parked until a growing count reaches the number each waits for, for the test doubles' "wait until the
/// code under test got here" helpers (a gate's arrivals, a clock's sleepers).
///
/// A bounded run of `Task.yield()` calls gives up on a busy machine and lets the test read a count before the code
/// under test reached it; a waiter parked here is resumed by the event itself, so it never returns early. The owner
/// keeps this inside its own lock and resumes the continuations it hands back after unlocking.
struct CountWaiters {
    /// The last ticket handed out.
    private var lastTicket = 0
    /// Parked waiters, by ticket.
    private var parked: [Int: CountWaiter] = [:]
    /// Tickets whose task was cancelled before it parked.
    private var cancelled: Set<Int> = []

    /// No waiters.
    init() {}

    /// A ticket for a waiter about to park, so its cancellation can find it.
    mutating func nextTicket() -> Int {
        lastTicket += 1
        return lastTicket
    }

    /// Parks `continuation` under `ticket` until the count reaches `target`. Hands the continuation back, for
    /// resuming at once, when `current` already reached `target` or the ticket's task was cancelled first.
    mutating func park(
        _ continuation: CheckedContinuation<Void, Never>, ticket: Int, target: Int, current: Int
    ) -> CheckedContinuation<Void, Never>? {
        if cancelled.remove(ticket) != nil || current >= target {
            return continuation
        }
        parked[ticket] = CountWaiter(target: target, continuation: continuation)
        return nil
    }

    /// Removes and returns the waiters `current` satisfies, for resuming after the owner's lock is released.
    mutating func takeReached(_ current: Int) -> [CheckedContinuation<Void, Never>] {
        let reached = parked.filter { $0.value.target <= current }
        reached.keys.forEach { parked.removeValue(forKey: $0) }
        return reached.values.map(\.continuation)
    }

    /// Removes the waiter of a cancelled task so it can be resumed, or remembers the ticket when it has not
    /// parked yet.
    mutating func cancel(_ ticket: Int) -> CheckedContinuation<Void, Never>? {
        guard let waiter = parked.removeValue(forKey: ticket) else {
            cancelled.insert(ticket)
            return nil
        }
        return waiter.continuation
    }
}

/// One parked waiter.
private struct CountWaiter {
    /// The count it waits for.
    let target: Int
    /// How to resume it.
    let continuation: CheckedContinuation<Void, Never>
}
