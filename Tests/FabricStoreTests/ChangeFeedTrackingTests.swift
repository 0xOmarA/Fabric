import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
import Testing

/// The change feed's waits as tracked waits, the commit signal's window and the watcher's safety net on a manual clock
/// (backbone 2.5, 3.7): every assertion follows quiescence, so nothing is polled and no real time passes.
@Suite(.scratchDirectory)
struct ChangeFeedTrackingTests {
    /// A wait for two subscriptions stays parked through the first and is resumed by the second, so a test publishes
    /// only once the code under test listens.
    @Test func countWaiterResumesAtTheSubscriptionThatMakesTheCount() async {
        // Arrange
        let feed = ChangeFeed()
        let activity = Activity.tracked()
        let waiter = activity.root("test.waitForTwo") { await feed.subscribed(atLeast: 2) }
        await activity.quiescent()
        let first = feed.subscribe([.summary])
        await activity.quiescent()
        let parkedAfterOne = activity.snapshot?.parked

        // Act
        let second = feed.subscribe([.timeline])
        let end = await waiter.value

        // Assert
        #expect(parkedAfterOne == ["test.waitForTwo"])
        #expect(end == .reached)
        #expect(feed.subscriberCount == 2)
        _ = (first, second)
    }

    /// A cancelled count wait ends `cancelled` without a subscription.
    @Test func cancelledCountWaitEndsCancelled() async {
        // Arrange
        let feed = ChangeFeed()
        let activity = Activity.tracked()
        let waiter = activity.root("test.waitForOne") { await feed.subscribed(atLeast: 1) }
        await activity.quiescent()

        // Act
        waiter.cancel()
        let end = await waiter.value

        // Assert
        #expect(end == .cancelled)
        #expect(activity.snapshot?.live == 0)
    }

    /// A tracked loop parked on its wakeups lets the activity be quiescent, and a publish counts it busy again until
    /// it has drained the record: after quiescence the loop has seen exactly the published records, once each.
    @Test func subscriberParkedOnItsWakeupsHasDrainedEachPublishAtQuiescence() async throws {
        // Arrange
        let feed = ChangeFeed()
        let activity = Activity.tracked()
        let subscription = feed.subscribeToEveryCommit()
        let drained = Mutex<[[CommitRecord]]>([])
        let loop = activity.root("test.consumer") {
            for await _ in subscription.wakeups {
                let records = subscription.drain()
                drained.withLock { $0.append(records) }
            }
        }
        await activity.quiescent()
        let beforePublish = drained.withLock { $0 }
        let record = try Self.record(1)

        // Act
        feed.publish(record)
        await activity.quiescent()
        let afterPublish = drained.withLock { $0 }
        loop.cancel()
        await loop.value

        // Assert
        #expect(beforePublish.isEmpty)
        #expect(afterPublish == [[record]])
    }

    /// The commit signal subscribes when it is made: three commits published before its run starts post one
    /// `storeCommitted` exactly one window after the run starts, not a nanosecond earlier, and nothing more.
    @Test func commitsBeforeThePosterRunsPostOnceAfterExactlyOneWindow() async throws {
        // Arrange
        let feed = ChangeFeed()
        let time = ManualTimeSource()
        let signals = RecordingSignals()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let poster = CommitSignalPoster(feed: feed, signals: signals, account: account, clock: .continuous(of: time.timeSource))
        for seq in 1...3 {
            feed.publish(try Self.record(Int64(seq)))
        }
        let running = time.activity.root("test.poster") { await poster.run() }
        await time.settle()
        let window = time.nextDeadline?.after

        // Act
        await time.advance(by: CommitSignalPoster.window - .nanoseconds(1))
        let beforeTheWindow = signals.posted
        await time.advance(by: .nanoseconds(1))
        let afterTheWindow = signals.posted
        await time.advance(by: CommitSignalPoster.window * 10)
        let later = signals.posted
        running.cancel()
        await running.value

        // Assert
        #expect(window == CommitSignalPoster.window)
        #expect(beforeTheWindow.isEmpty)
        #expect(afterTheWindow == [.storeCommitted(account)])
        #expect(later == [.storeCommitted(account)])
        #expect(time.sleeperCount == 0)
    }

    /// The cross-process watcher checks on a poke at once, and otherwise exactly every safety interval: a commit of
    /// another connection is published as a coarse record at the interval, not a nanosecond earlier.
    @Test func watcherChecksOnAPokeAndAtExactlyTheSafetyInterval() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let readers = try fixture.readers()
        let writer = try await fixture.writer()
        let baseline = try await readers.read { _ in () }.version
        let time = ManualTimeSource()
        let watched = ChangeFeed()
        let subscription = watched.subscribeToEveryCommit()
        let watcher = CrossProcessCommitWatcher(
            readers: readers, feed: watched, signals: RecordingSignals(), account: fixture.account, time: time.timeSource,
            baseline: baseline)
        let running = time.activity.root("test.watcher") { await watcher.run() }
        await time.settle()
        let first = try await writer.insertProbe(label: "first")
        await time.settle()
        let beforeThePoke = subscription.drain()
        watcher.poke()
        await time.settle()
        let afterThePoke = subscription.drain()
        let second = try await writer.insertProbe(label: "second")

        // Act
        await time.advance(by: CrossProcessCommitWatcher.safetyInterval - .nanoseconds(1))
        let beforeTheInterval = subscription.drain()
        await time.advance(by: .nanoseconds(1))
        let atTheInterval = subscription.drain()
        running.cancel()
        await running.value

        // Assert
        #expect(beforeThePoke.isEmpty)
        #expect(afterThePoke.map(\.version) == [first.version])
        #expect(beforeTheInterval.isEmpty)
        #expect(atTheInterval.map(\.version) == [second.version])
        #expect(atTheInterval.map(\.origin) == [.otherProcess])
    }

    /// A record at `seq` of generation 1 that changed every kind.
    private static func record(_ seq: Int64) throws -> CommitRecord {
        CommitRecord(commitSeq: try CommitSeq(seq), generation: try OwnershipGeneration(1), origin: .otherProcess, changes: .everything)
    }
}

/// Process signals that record every post and deliver nothing.
private final class RecordingSignals: ProcessSignals {
    /// The posts in order.
    private let posts = Mutex<[ProcessSignal]>([])

    /// Nothing posted yet.
    init() {}

    /// The posts so far.
    var posted: [ProcessSignal] {
        posts.withLock { $0 }
    }

    /// Records the post.
    func post(_ signal: ProcessSignal) {
        posts.withLock { $0.append(signal) }
    }

    /// Nothing ever arrives.
    func incoming() -> TrackedStream<ProcessSignal> {
        .ended()
    }
}
