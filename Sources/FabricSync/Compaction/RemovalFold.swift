package import FabricCore
package import FabricStore
internal import FabricWork
internal import os

/// Folds the account store's write-ahead log back into the file and empties it soon after a removal (DC 16 "Removals
/// leave the disk"): a deleted message, a removed reaction, a taken-back vote and an edit that replaces text.
///
/// `secure_delete` zeroes what a removal frees in the database file, but the log still holds the page images written
/// before it, the removed text among them, until a checkpoint copies the newer images over and the log restarts or is
/// truncated; without this, a quiet account kept them until a compaction run, every 20,000 commits. So the transaction
/// that applies a removal adds a mark (`mark(removing:in:)`, `job_mark` under `job`, which no drain runs), and the
/// owner's fold reads the marks, waits `gather` after the first so a burst of removals costs one fold, then runs
/// `wal_checkpoint(TRUNCATE)` on a connection that never waits: every frame is copied into the file and the log is cut
/// to zero bytes. A reader that holds the log (in any process) makes the attempt `deferred`; the fold tries again every
/// `retry` until one passes. Then it deletes the marks it read before that attempt (a removal committed meanwhile keeps
/// its mark and folds again) and truncates once more, so the log does not keep the frames of that delete either.
///
/// The bound: while the owner runs, the log holding a removal is emptied `gather` after the removal's commit when no
/// reader holds it, and within `retry` of the last reader letting go otherwise. The marks are durable, so a process
/// that ends before the fold (a quit, a kill, a crash, a yield to the other process) leaves them, and the next owner of
/// the account folds `gather` after its lease begins.
///
/// One per owner, run for the lease (`RemovalFoldLoop`).
///
/// ```swift
/// let fold = RemovalFold(writer: writer, readers: readers, feed: feed, checkpointer: WALCheckpointer(writer: writer, profile: profile), time: time)
/// try await fold.run()
/// ```
package actor RemovalFold {
    /// The `job_mark` job of the removals waiting for a fold, and the job name of the fold's commits.
    package static let job: JobName = JobName("store.removalFold")
    /// How long after the first waiting removal the fold runs, so a burst of removals costs one fold.
    package static let gather = Duration.seconds(2)
    /// How long after an attempt a reader kept from truncating the next one runs.
    package static let retry = Duration.seconds(5)
    /// The most marks one fold reads and deletes; more are folded by the next.
    static let markLimit = 1_000

    /// The lease's writer.
    private let writer: FencedWriter
    /// The store's readers.
    private let readers: ReaderPool
    /// The writer's change feed.
    private let feed: ChangeFeed
    /// Runs `TRUNCATE` on a connection of its own that never waits.
    private let checkpointer: any CompactionCheckpointer
    /// The clock the waits run on.
    private let clock: OpenedClock
    /// The instant commits are stamped with.
    private let instants: ContinuousReading
    /// The lease's tracked activity.
    private let activity: Activity
    /// Wakes the loop on a commit that may have added a mark.
    private let signal = WakeSignal()
    /// When the oldest waiting removal was first seen, nil while none waits.
    private var firstSeen: ClockReading?
    /// When the next attempt may run after a deferred one, nil when none was deferred.
    private var retryAt: ClockReading?

    /// A fold of the store `writer` owns, reading through `readers`, woken by `feed`, truncating through
    /// `checkpointer`, on `time`.
    package init(writer: FencedWriter, readers: ReaderPool, feed: ChangeFeed, checkpointer: any CompactionCheckpointer, time: TimeSource) {
        self.writer = writer
        self.readers = readers
        self.feed = feed
        self.checkpointer = checkpointer
        clock = .continuous(of: time)
        instants = ContinuousReading(time.continuous)
        activity = time.activity
    }

    /// Adds the mark of a removal of `event` in the transaction that applies it.
    package static func mark(removing event: EventId, in txn: inout WriteTransaction) throws(StoreFailure) {
        try JobMarks.add(job: job, item: Array(event.rawValue.utf8), priority: MarkPriority(0), in: &txn)
    }

    /// Runs until cancelled or the store fails.
    package func run() async throws(StoreFailure) {
        let subscription = feed.subscribe([.redactions, .relations])
        let end = await withTrackedTaskGroup(in: activity, of: RemovalFoldEnd.self) { group in
            group.addTask("removalFold.commits") {
                for await _ in subscription.wakeups {
                    _ = subscription.drain()
                    self.signal.notify()
                }
                return .stopped
            }
            group.addTask("removalFold.loop") {
                await self.loop()
            }
            let first = await group.next() ?? .stopped
            group.cancelAll()
            return first
        }
        if case .failed(let failure) = end {
            throw failure
        }
    }

    /// Looks until cancelled, sleeping to the next attempt or the next commit of interest.
    private func loop() async -> RemovalFoldEnd {
        while !Task.isCancelled {
            let generation = signal.generation
            let wake: ClockReading?
            do {
                wake = try await look()
            } catch .fenced {
                return .stopped
            } catch {
                Log.store.error("removal fold stopped: \(cases: error)")
                return .failed(error)
            }
            if let wake {
                _ = await clock.wait(until: wake, or: signal, since: generation)
            } else {
                await signal.wait(since: generation)
            }
        }
        return .stopped
    }

    /// One look: folds when a removal waits and its time came; returns when to look next, nil when nothing waits.
    /// `run` looks at each wake; a test looks itself at the instants it forces on the manual clock.
    package func look() async throws(StoreFailure) -> ClockReading? {
        let marks = try await readers.read { snapshot throws(StoreFailure) in
            try JobMarks.next(job: Self.job, limit: Self.markLimit, in: snapshot)
        }.value
        guard !marks.isEmpty else {
            firstSeen = nil
            retryAt = nil
            return nil
        }
        let now = clock.now
        let first = firstSeen ?? now
        firstSeen = first
        let due = max(first.advanced(by: Self.gather), retryAt ?? first)
        guard now >= due else {
            return due
        }
        guard case .truncated = try await checkpointer.truncate() else {
            let next = now.advanced(by: Self.retry)
            retryAt = next
            return next
        }
        let instant = instants.now
        _ = try await writer.write(.job(Self.job, TraceID.random()), context: CommitContext(attention: .none, now: instant, receivedAt: instant)) {
            txn throws(StoreFailure) in
            for mark in marks {
                try JobMarks.remove(job: Self.job, item: mark.item, in: &txn)
            }
        }
        _ = try await checkpointer.truncate()
        firstSeen = nil
        retryAt = nil
        Log.store.info("write-ahead log folded after \(marks.count, privacy: .public) removals")
        return marks.count == Self.markLimit ? clock.now : nil
    }
}

/// How the fold's tasks ended.
private enum RemovalFoldEnd: Sendable {
    /// Cancelled, or ownership ended.
    case stopped
    /// The store failed.
    case failed(StoreFailure)
}
