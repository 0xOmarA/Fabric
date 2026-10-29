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
/// The poster subscribes to the feed when it is made, not when `run()` starts, so a commit between the two is posted
/// too, and a test that makes the poster, commits and then runs it sees one signal after exactly one window of its
/// manual clock (backbone 3.7). Its wakeups and its window are tracked waits.
///
/// ```swift
/// let poster = CommitSignalPoster(feed: feed, signals: signals, account: key, clock: .continuous(of: time))
/// await poster.run()   // a helper task of the owner's lease
/// ```
package struct CommitSignalPoster: Sendable {
    /// The trailing-edge window.
    package static let window: Duration = .milliseconds(100)

    /// The owner's change feed, subscribed to every commit since the poster was made.
    private let subscription: ChangeSubscription
    /// Cross-process wakeups.
    private let signals: any ProcessSignals
    /// The account the store belongs to.
    private let account: AccountKey
    /// The clock of the window.
    private let clock: OpenedClock

    /// A poster for one account's store, subscribed to `feed` from now on.
    package init(feed: ChangeFeed, signals: any ProcessSignals, account: AccountKey, clock: OpenedClock) {
        subscription = feed.subscribeToEveryCommit()
        self.signals = signals
        self.account = account
        self.clock = clock
    }

    /// Posts on the trailing edge of each window with commits, until the calling task is cancelled.
    package func run() async {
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
