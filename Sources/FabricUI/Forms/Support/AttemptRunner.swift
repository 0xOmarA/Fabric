internal import FabricPresentation

/// How a bounded attempt ended.
nonisolated package enum RunEnd<Value: Sendable & Equatable>: Sendable, Equatable {
    /// The operation returned this value.
    case finished(Value)
    /// The deadline passed first; the operation may still be running in the background.
    case timedOut
}

/// Runs one asynchronous operation of a form at a time and promises that it ends exactly once: with the operation's
/// value, or with `timedOut` when the deadline passes first (EI E7, ES 1.8.11: no form waits forever).
///
/// A newer `start` or a `cancel` makes every earlier attempt stale: its late value, or its late deadline, is discarded
/// and never reaches the form. The operation runs as a child task of the runner's own `ModelTasks`, so closing the
/// form cancels it, and the deadline is measured on an injected clock, so tests pass it by hand.
///
/// ```swift
/// runner.start(limit: .seconds(30)) { await gateway.rename(name) } ended: { end in show(end) }
/// ```
package final class AttemptRunner<Value: Sendable & Equatable> {
    /// Measures the deadline.
    private let clock: any Clock<Duration>
    /// Owns the operation.
    private let work = ModelTasks()
    /// Owns the deadline.
    private let timer = ModelTasks()
    /// The number of the attempt that may still end.
    private var attempt = 0
    /// How many ends were thrown away because their attempt was stale (tests and diagnostics): a late value after a
    /// timeout, a cancel or a newer attempt.
    package private(set) var discarded = 0

    /// A runner whose deadlines are measured on `clock`.
    package init(clock: any Clock<Duration> = ContinuousClock()) {
        self.clock = clock
    }

    /// The number of tasks still running (tests and diagnostics): the operation's and the deadline's.
    package var runningTasks: Int {
        work.count + timer.count
    }

    /// Starts `operation`; `ended` is called once, on the main actor, unless a newer attempt or `cancel()` came first.
    package func start(
        limit: Duration, operation: @escaping @Sendable () async -> Value, ended: @escaping @MainActor (RunEnd<Value>) -> Void
    ) {
        attempt += 1
        let mine = attempt
        work.cancelAll()
        timer.cancelAll()
        let clock = clock
        work.spawn { [weak self] in
            let value = await operation()
            self?.end(.finished(value), attempt: mine, ended)
        }
        timer.spawn { [weak self] in
            do {
                try await clock.sleep(for: limit)
            } catch {
                return
            }
            self?.end(.timedOut, attempt: mine, ended)
        }
    }

    /// Makes the running attempt stale: nothing of it reaches the form any more.
    package func cancel() {
        attempt += 1
        work.cancelAll()
        timer.cancelAll()
    }

    /// Ends the attempt `mine` once.
    private func end(_ end: RunEnd<Value>, attempt mine: Int, _ ended: @MainActor (RunEnd<Value>) -> Void) {
        guard mine == attempt else {
            discarded += 1
            return
        }
        attempt += 1
        work.cancelAll()
        timer.cancelAll()
        ended(end)
    }
}
