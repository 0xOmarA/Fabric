internal import FabricAccount
internal import FabricCore
internal import FabricStore
internal import Synchronization

/// Tells the proactive refresh timer when the first sync segment of the lease, and of every wake after it, has
/// committed (EI 1.10's quiet moments): the lease's `firstSegmentCommitted` and `didWake` refresh moments.
///
/// Each wait is a latch on the lease's change feed (`ChangeFeed.latch(setBy:)`), set by a commit of a sync response's
/// final segment and registered when the wait starts: when the lease is built, and at every wake. A latch only sees the
/// commits published after it was registered, so a segment that committed before the Mac slept never counts as the
/// wake's first, however late a task gets to it. `woke()` swaps the latch and publishes `didWake` under one lock, and
/// `run()` publishes `firstSegmentCommitted` under that lock only while the latch it saw set is still the current one,
/// so the timer always hears a wake before the segment that follows it, and never hears a segment for a wake that
/// came after it.
///
/// ```swift
/// let segments = FirstSegmentWatch(feed: feed, moments: refreshMoments)   // when the lease is built
/// group.addTask { await segments.run() }                                   // a helper of the lease
/// segments.woke()                                                          // at every `didWake`, before the network hears it
/// ```
final class FirstSegmentWatch: Sendable {
    /// The lease's change feed.
    private let feed: ChangeFeed
    /// The refresh timer's moments.
    private let moments: TrackedFanOut<RefreshMoment>
    /// The latch of the segment awaited, and whether the watch ended.
    private let state: Mutex<SegmentWait>
    /// Notified when a wake registers a new latch, for a `run()` that announced the last one.
    private let rearmed = WakeSignal()

    /// A watch over `feed` that publishes into `moments`, waiting for the lease's first segment from now on.
    init(feed: ChangeFeed, moments: TrackedFanOut<RefreshMoment>) {
        self.feed = feed
        self.moments = moments
        state = Mutex(SegmentWait(latch: Self.latch(on: feed), ended: false))
    }

    /// The Mac woke: publishes `didWake` and waits for the first segment that commits from now on, in place of any
    /// segment still awaited. After `run()` ended it only publishes the moment.
    func woke() {
        state.withLock { wait in
            wait.latch?.cancel()
            wait.latch = wait.ended ? nil : Self.latch(on: feed)
            moments.publish(.didWake)
        }
        rearmed.notify()
    }

    /// Publishes `firstSegmentCommitted` once for the lease and once for every wake, when the awaited segment commits,
    /// until the calling task is cancelled; then leaves the feed.
    func run() async {
        defer { end() }
        while !Task.isCancelled {
            let (awaited, generation) = state.withLock { ($0.latch, rearmed.generation) }
            guard let awaited else {
                await rearmed.wait(since: generation)
                continue
            }
            for await _ in awaited.wakeups where awaited.isSet {
                break
            }
            announce(awaited)
        }
    }

    /// Publishes `firstSegmentCommitted` when `latch` is set and still the one awaited, and stops awaiting it.
    private func announce(_ latch: CommitLatch) {
        state.withLock { wait in
            guard wait.latch === latch, latch.isSet else {
                return
            }
            latch.cancel()
            wait.latch = nil
            moments.publish(.firstSegmentCommitted)
        }
    }

    /// Leaves the feed for good.
    private func end() {
        state.withLock { wait in
            wait.latch?.cancel()
            wait.latch = nil
            wait.ended = true
        }
    }

    /// A latch on `feed` set by the next commit of a final segment.
    private static func latch(on feed: ChangeFeed) -> CommitLatch {
        feed.latch { record in OwnerParts.isFinalSegment(record) }
    }
}

/// What a `FirstSegmentWatch` waits for.
private struct SegmentWait {
    /// The latch of the segment awaited; `nil` once it was announced, until the next wake.
    var latch: CommitLatch?
    /// Whether `run()` ended.
    var ended: Bool
}
