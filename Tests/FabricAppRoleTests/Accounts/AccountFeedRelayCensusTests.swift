import FabricAccount
import FabricAppRole
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The account feed relay's watched feed counts in the UI feed's census (backbone 6.4, CR-W13-70): while another process
/// owns the account, the relay republishes a cross-process watcher's records from a feed of its own, built over
/// `ChangeFeed.census`, so its subscription shows in the composition's `feed.subscribers` and leaves it once the relay
/// stops watching.
///
/// Over a real account store (`AppScene`), an ownership that never comes and signals nobody posts, on a manual clock
/// nothing advances: the watcher's start is the relay's own signal (`watcherStarts`), and nothing waits on real time.
@MainActor
@Suite(.scratchDirectory)
struct AccountFeedRelayCensusTests {
    /// Subscriptions of the census.
    private static let subscribers = CensusMeasure.live(CensusName("feed.subscribers"))

    /// The UI feed carries one subscription, the test's; once the relay's watcher runs, the census counts that one and the
    /// watched feed's subscription to every commit; once the run is cancelled, it is back at the test's one.
    @Test func watchedFeedSubscriptionCountsInTheUIFeedCensusUntilTheRelayStops() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn().key
        let sealing = scene.custodian.sealingKey(for: account)
        let readers = try ReaderPool(
            store: StoreLocation(root: scene.paths, account: account), connections: ReaderCount(1), profile: .host, sealing: sealing)
        let census = ResourceCensus.standalone()
        let feed = ChangeFeed(census: census)
        let ui = feed.subscribeToEveryCommit()
        let time = ManualTimeSource()
        let relay = AccountFeedRelay(
            account: account, ownership: NeverOwned(), readers: readers, feed: feed, signals: UnpostedSignals(), sealing: sealing,
            time: time.timeSource, position: await FeedPosition.current(of: readers))
        let baseline = census.snapshot()[Self.subscribers]
        let running = time.activity.root("test.relay") { await relay.run() }

        // Act
        await relay.watcherStarts.wait(since: 0)
        let watching = census.snapshot()[Self.subscribers]
        running.cancel()
        await running.value
        let stopped = census.snapshot()[Self.subscribers]

        // Assert
        #expect(baseline == 1)
        #expect(watching == baseline + 1)
        #expect(stopped == baseline)
        withExtendedLifetime(ui) {}
    }
}

/// An ownership that never comes to this process: no change is ever published.
private final class NeverOwned: OwnerFeedSource {
    /// The subscribers of changes, never published to.
    private let changes = TrackedFanOut<OwnershipChange>(buffering: .unbounded)

    /// Nobody subscribed.
    init() {}

    /// A fresh subscription to the changes, which never yields.
    func stateChanges() -> TrackedStream<OwnershipChange> {
        changes.subscribe()
    }

    /// This process does not own the account.
    func ownerFeed(of account: AccountKey) async -> OwnerFeedLookup {
        .notOwning
    }
}

/// Process signals another process never posts: every subscription waits until its consumer is cancelled.
private final class UnpostedSignals: ProcessSignals {
    /// The subscriptions, never published to.
    private let subscribers = TrackedFanOut<ProcessSignal>(buffering: .unbounded)

    /// No subscriber.
    init() {}

    /// Drops `signal`: the relay posts nothing in this test.
    func post(_ signal: ProcessSignal) {}

    /// A fresh subscription, which never yields.
    func incoming() -> TrackedStream<ProcessSignal> {
        subscribers.subscribe()
    }
}
