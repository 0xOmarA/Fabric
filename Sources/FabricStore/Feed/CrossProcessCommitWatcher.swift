package import FabricCore
internal import os

/// Publishes a coarse commit record in a process that only reads a store (backbone 2.5).
///
/// When `store_meta.commit_seq` (or the generation) has moved since the last check, the watcher publishes a
/// record whose `changes` are every kind at `.account` scope and whose origin is `.otherProcess`, so reader
/// caches keyed by `StoreVersion` drop what they hold (backbone 3.5, C14). It checks on every
/// `storeCommitted(account)` wakeup, on every `poke()` (activation, wake, role change) and every 5 minutes as
/// a safety net; a lost wakeup costs latency, never correctness.
///
/// Its three waits (signals, pokes, the safety net) are tracked waits of `time`'s activity (backbone 3.7), so a test on
/// a manual clock settles after a poke and advances exactly the safety interval to see the periodic check.
///
/// ```swift
/// let watcher = CrossProcessCommitWatcher(readers: pool, feed: feed, signals: signals, account: key,
///                                         time: time, baseline: version)
/// await watcher.run()   // a child task of the relay
/// ```
package actor CrossProcessCommitWatcher {
    /// The safety-net interval (no sub-minute idle timers, Law 20 budget).
    package static let safetyInterval: Duration = .seconds(300)

    /// The store's readers.
    private let readers: ReaderPool
    /// The in-process feed coarse records are published to.
    private let feed: ChangeFeed
    /// Cross-process wakeups.
    private let signals: any ProcessSignals
    /// The account whose `storeCommitted` signals count.
    private let account: AccountKey
    /// The clock of the safety net.
    private let clock: OpenedClock
    /// The tracked tasks the watcher's loops are counted in.
    private let activity: Activity
    /// Explicit check requests.
    private let pokes: TrackedStream<Void>
    /// Their continuation.
    private let pokeContinuation: TrackedStream<Void>.Continuation
    /// The version the last check saw.
    private var last: StoreVersion

    /// A watcher that treats `baseline` (the version the process last read) as already published.
    package init(
        readers: ReaderPool, feed: ChangeFeed, signals: any ProcessSignals, account: AccountKey,
        time: TimeSource, baseline: StoreVersion
    ) {
        self.readers = readers
        self.feed = feed
        self.signals = signals
        self.account = account
        clock = .continuous(of: time)
        activity = time.activity
        last = baseline
        /// The poke stream, buffering at most one poke, and its continuation.
        let pair = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        pokes = pair.stream
        pokeContinuation = pair.continuation
    }

    /// Ends the poke stream.
    deinit {
        pokeContinuation.finish()
    }

    /// Reads the store's version and publishes a coarse record when it moved.
    package func check() async throws(StoreFailure) -> WatcherCheck {
        let current = try await readers.read { _ in () }.version
        guard current != last else {
            return .unchanged(current)
        }
        last = current
        let record = CommitRecord(
            commitSeq: current.commitSeq, generation: current.generation, origin: .otherProcess, changes: .everything)
        feed.publish(record)
        return .published(record)
    }

    /// Requests a check (activation, wake, role change).
    package nonisolated func poke() {
        pokeContinuation.yield(())
    }

    /// Checks on signals, pokes and the safety net until the calling task is cancelled.
    package func run() async {
        await withTrackedDiscardingTaskGroup(in: activity) { group in
            group.addTask("store.commitWatcher.signals") { await self.checkOnSignals() }
            group.addTask("store.commitWatcher.pokes") { await self.checkOnPokes() }
            group.addTask("store.commitWatcher.safetyNet") { await self.checkPeriodically() }
        }
    }

    /// Checks after every `storeCommitted` signal for this account.
    private func checkOnSignals() async {
        for await signal in signals.incoming() where signal == .storeCommitted(account) {
            await checkLoggingFailures()
        }
    }

    /// Checks after every poke.
    private func checkOnPokes() async {
        for await _ in pokes {
            await checkLoggingFailures()
        }
    }

    /// Checks every `safetyInterval` until cancelled.
    private func checkPeriodically() async {
        while !Task.isCancelled {
            do {
                try await clock.sleep(for: Self.safetyInterval)
            } catch {
                return
            }
            await checkLoggingFailures()
        }
    }

    /// One check; a storage failure is logged and the next wakeup tries again.
    private func checkLoggingFailures() async {
        do {
            _ = try await check()
        } catch {
            Log.store.error("commit watcher could not read the store: \(String(describing: error), privacy: .public)")
        }
    }
}

/// What one watcher check found.
package enum WatcherCheck: Sendable, Equatable {
    /// The store is still at this version.
    case unchanged(StoreVersion)
    /// The store moved; this coarse record was published.
    case published(CommitRecord)
}
