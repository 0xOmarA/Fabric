package import FabricCore
package import FabricStore

/// The history fetch as a supervised loop of the app's lease (`docs/research/search-coverage.md` 2.2): it drains the
/// fetch at once, then on every commit and every recovery of the network (the drain's wakeups), on every Retry or ask
/// of the progress board, and when the earliest failed room's backoff ends. The background agent never runs it.
///
/// When the fetch has finished (no joined room has a gap it may page) or is paused for power, the loop holds no timer:
/// it waits for the next commit. Its only timer is a failed room's backoff, which ends at the room's sixth failure.
///
/// ```swift
/// group.addTask("owner.historyFetch") { try await supervisor.supervise { _ in HistoryFetchLoop(fetch: fetch, wakeups: owner.drainWakeups, time: time) } }
/// ```
package struct HistoryFetchLoop: SupervisedLoop {
    /// `historyFetch`.
    package static let name = LoopName("historyFetch")

    /// The fetch.
    private let fetch: HistoryFetch
    /// Commits and recoveries, one subscription per run.
    private let wakeups: TrackedFanOut<Void>
    /// The clocks of the retry timer and the loop's activity.
    private let time: TimeSource

    /// A loop over `fetch`, woken by `wakeups`.
    package init(fetch: HistoryFetch, wakeups: TrackedFanOut<Void>, time: TimeSource) {
        self.fetch = fetch
        self.wakeups = wakeups
        self.time = time
    }

    /// Drains on every wakeup until cancelled.
    package func run(liveness: LivenessReporter) async throws(LoopExit) {
        let commits = wakeups.subscribe()
        let asks = fetch.wakeups()
        let triggers = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let sink = triggers.continuation
        let clock = OpenedClock.continuous(of: time)
        let fetch = fetch
        _ = sink.yield(())
        await withTrackedDiscardingTaskGroup(in: time.activity) { group in
            group.addTask("historyFetch.wakeups") {
                for await _ in commits {
                    _ = sink.yield(())
                }
            }
            group.addTask("historyFetch.asks") {
                for await _ in asks {
                    _ = sink.yield(())
                }
            }
            var armed: Duration?
            for await _ in triggers.stream {
                if let due = armed, clock.elapsed() >= due {
                    armed = nil
                }
                let stop = await fetch.drain()
                liveness.progressed()
                switch stop {
                case .retry(let after):
                    let due = clock.elapsed() + after
                    guard armed.map({ due < $0 }) ?? true else {
                        continue
                    }
                    armed = due
                    group.addTask("historyFetch.retry") {
                        do {
                            try await clock.sleep(for: after)
                        } catch {
                            return
                        }
                        _ = sink.yield(())
                    }
                case .finished, .waitingForNotifications, .paused:
                    continue
                case .cancelled:
                    group.cancelAll()
                    return
                }
            }
            group.cancelAll()
        }
    }
}
