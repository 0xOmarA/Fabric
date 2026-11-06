package import FabricCore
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
/// form cancels it. The deadline is measured on the continuous clock of the injected `TimeSource` (backbone 3.7,
/// CR-W13-41) as a tracked task of its activity, so a test that moves a manual clock past the limit reads `timedOut`
/// when `advance` returns, and `operationSettled()` waits for the operation alone.
///
/// ```swift
/// let runner = AttemptRunner<Outcome>(time: time)
/// runner.start(limit: .seconds(30)) { await gateway.rename(name) } ended: { end in show(end) }
/// ```
package final class AttemptRunner<Value: Sendable & Equatable> {
    /// Measures the deadline.
    private let clock: OpenedClock
    /// The activity the deadline task is counted in.
    private let activity: Activity
    /// Owns the operation.
    private let work: ModelTasks
    /// Owns the deadline.
    private let timer: ModelTasks
    /// The number of the attempt that may still end.
    private var attempt = 0
    /// How many ends were thrown away because their attempt was stale (tests and diagnostics): a late value after a
    /// timeout, a cancel or a newer attempt.
    package private(set) var discarded = 0

    /// A runner whose deadlines are measured on the continuous clock of `time`, its tasks counted in `census`.
    ///
    /// The panes `AccountSettings` builds lazily (sessions, notification settings) pass the account's census
    /// (`ChangeFeed.census`), so on a manual clock their loads and actions are tracked tasks of the composition's
    /// activity wherever the pane was first asked for, and a test's rest waits for them. Every other form keeps the
    /// default, the window's form sheets included (invite and its people suggestions, report, create room, room
    /// settings, the directory, the space explorer, the log export): its tasks count in the activity of the task that
    /// built the runner (`ModelTasks`), so a test opens such a form inside a scene operation (ES 1.13.5, CR-W13-91).
    package init(time: TimeSource, census: ResourceCensus = .standalone()) {
        clock = .continuous(of: time)
        activity = time.activity
        work = ModelTasks(census: census)
        timer = ModelTasks(census: census)
    }

    /// The number of tasks still running (tests and diagnostics): the operation's and the deadline's, a cancelled one
    /// included until it returns.
    package var runningTasks: Int {
        work.count + timer.count
    }

    /// Whether no operation runs; a pending deadline does not count.
    package var isSettled: Bool {
        work.count == 0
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
        timer.spawn(tracked: activity, "form.attemptDeadline") { [weak self] in
            do throws(CancellationError) {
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

    /// Returns once no operation of this runner runs, a cancelled or timed-out one included until it returns; the
    /// deadline is never awaited (it ends only when the clock passes it). Tests act, await this, then assert.
    package func operationSettled() async {
        await work.settled()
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
