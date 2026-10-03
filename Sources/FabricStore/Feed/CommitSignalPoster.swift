package import FabricCore

/// Tells other Fabric processes that the owner committed: `storeCommitted(account)` at most once per 100 ms
/// per account, on the trailing edge (backbone 2.5).
///
/// After the first commit of a quiet period the poster waits 100 ms, then posts once for every commit of
/// that window, so a catch-up of 300 commits wakes the reading processes a handful of times. A lost signal
/// costs latency, never correctness: readers also check on activation, on wake and every 5 minutes
/// (`CrossProcessCommitWatcher`). It runs as a child task of the owner's account runtime for the lifetime of
/// its writer.
///
/// ```swift
/// async let posting: Void = CommitSignalPoster(feed: feed, signals: signals, account: key,
///                                              clock: TimeSource.system.continuous).run()
/// ```
package struct CommitSignalPoster: Sendable {
    /// The trailing-edge window.
    package static let window: Duration = .milliseconds(100)

    /// The owner's change feed.
    private let feed: ChangeFeed
    /// Cross-process wakeups.
    private let signals: any ProcessSignals
    /// The account the store belongs to.
    private let account: AccountKey
    /// The clock of the window.
    private let clock: any Clock<Duration>

    /// A poster for one account's store.
    package init(feed: ChangeFeed, signals: any ProcessSignals, account: AccountKey, clock: any Clock<Duration>) {
        self.feed = feed
        self.signals = signals
        self.account = account
        self.clock = clock
    }

    /// Posts on the trailing edge of each window with commits, until the calling task is cancelled.
    package func run() async {
        let subscription = feed.subscribeToEveryCommit()
        for await _ in subscription.wakeups {
            do {
                try await clock.sleep(for: Self.window)
            } catch {
                return
            }
            // A wakeup buffered during the window finds its records already drained by the post before it.
            guard !subscription.drain().isEmpty else {
                continue
            }
            signals.post(.storeCommitted(account))
        }
    }
}
