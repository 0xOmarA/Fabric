/// Polls `condition` until it holds, failing with `HarnessFailure.timedOut` after `timeout`.
///
/// Tests never sleep for a fixed time: they wait for the observable condition, so a slow machine slows a test
/// down instead of failing it and a fast one does not pay for slack. `what` names the condition in the
/// failure. A failure thrown by `condition` ends the wait at once (a `HarnessFailure` as it is, any other
/// error as `HarnessFailure.malformed`), and so does cancellation of the waiting task. The deadline and the pauses
/// between polls run on `clock`, the continuous clock unless a test of the polling itself hands in a clock it
/// drives, so that test counts polls instead of racing the machine's load.
///
/// ```swift
/// try await eventually("the proxy to hold four requests") { try await proxy.pending().inFlight == 4 }
/// ```
package func eventually<PollClock: Clock<Duration>>(
    _ what: String,
    timeout: Duration = .seconds(10),
    interval: Duration = .milliseconds(10),
    clock: PollClock = ContinuousClock(),
    _ condition: () async throws -> Bool
) async throws(HarnessFailure) {
    let _: Void = try await eventuallyFinds(what, timeout: timeout, interval: interval, clock: clock) {
        () async throws -> Void? in
        try await condition() ? () : nil
    }
}

/// Polls `produce` until it returns a value and returns that value, failing with `HarnessFailure.timedOut`
/// after `timeout` on `clock`; the value form of `eventually`.
///
/// Every poll that returns nothing is followed by a check of the deadline, so a poll always runs at least once and
/// the last one may run after the deadline when a pause overran it (a loaded machine wakes the task late).
///
/// ```swift
/// let line = try await eventuallyFinds("the peer answers") { peer.answer(to: id) }
/// ```
package func eventuallyFinds<Value, PollClock: Clock<Duration>>(
    _ what: String,
    timeout: Duration = .seconds(10),
    interval: Duration = .milliseconds(10),
    clock: PollClock = ContinuousClock(),
    _ produce: () async throws -> Value?
) async throws(HarnessFailure) -> Value {
    let deadline = clock.now.advanced(by: timeout)
    while true {
        if let value = try await attempt(what, produce) {
            return value
        }
        guard clock.now < deadline else {
            throw .timedOut(what: what)
        }
        do {
            try await clock.sleep(for: interval)
        } catch {
            /* sleep only throws CancellationError */
            throw .timedOut(what: "\(what) (cancelled)")
        }
    }
}

/// Runs one poll, keeping a harness failure as it is and classifying any other error.
private func attempt<Value>(_ what: String, _ produce: () async throws -> Value?) async throws(HarnessFailure) -> Value? {
    do {
        return try await produce()
    } catch let failure as HarnessFailure {
        throw failure
    } catch {
        /* The poll belongs to a test body, which may throw anything; its text is the reason. */
        throw .malformed(what: what, reason: "\(error)")
    }
}
