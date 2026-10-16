/// Waits for `body` and returns its value, failing with `HarnessFailure.timedOut` once `timeout` passes on `clock`,
/// whether or not `body` has ended by then.
///
/// The deadline guards against a hang; it never synchronises. A wait that cannot be phrased as a condition to poll
/// (`eventually`) goes through here: an intent engine's `outcome()`, the first element of a stream. `body` runs in a
/// task of its own that this wait never awaits. A task group would await every child before it returns, so a body that
/// ignores cancellation (an `outcome()` that ends only when its intent settles) would hold the wait past its deadline
/// and hang the run instead of failing it. At the deadline, or when the waiting task is cancelled, the body's task is
/// cancelled and left to end on its own; its value, if one ever comes, is dropped. Cancellation of the waiting task
/// fails the wait at once with `what` marked "(cancelled)", as it does `eventually`. The deadline runs on `clock`, the
/// continuous clock unless a test of the wait itself hands in a clock it drives.
///
/// ```swift
/// let outcome = try await withinDeadline("the intent settles", timeout: .seconds(30)) { await handle.outcome() }
/// ```
package func withinDeadline<Value: Sendable, DeadlineClock: Clock<Duration>>(
    _ what: String,
    timeout: Duration,
    clock: DeadlineClock = ContinuousClock(),
    _ body: @escaping @Sendable () async -> Value
) async throws(HarnessFailure) -> Value {
    /* The first settlement wins: a later one finds the one-element buffer full and is dropped. */
    let (settlements, settle) = AsyncStream.makeStream(of: DeadlineSettlement<Value>.self, bufferingPolicy: .bufferingOldest(1))
    let work = Task {
        settle.yield(.ended(await body()))
    }
    let timer = Task {
        do {
            try await clock.sleep(for: timeout)
        } catch {
            /* sleep only throws CancellationError: the wait ended before its deadline */
            return
        }
        settle.yield(.passed)
    }
    defer {
        work.cancel()
        timer.cancel()
        settle.finish()
    }
    var next = settlements.makeAsyncIterator()
    switch await next.next() {
    case .ended(let value):
        return value
    case .passed:
        throw .timedOut(what: what)
    case nil:
        /* The stream ends unsettled only when the waiting task is cancelled. */
        throw .timedOut(what: "\(what) (cancelled)")
    }
}

/// How a bounded wait settled, whichever came first.
private enum DeadlineSettlement<Value: Sendable>: Sendable {
    /// The body ended with this value.
    case ended(Value)
    /// The deadline passed first.
    case passed
}
