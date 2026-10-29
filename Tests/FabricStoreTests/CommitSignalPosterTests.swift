import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
import Testing

/// The owner's coalesced `storeCommitted` signal for commits of a real writer (backbone 2.5), on a manual clock: the
/// window is a tracked sleep the test advances, so "nothing before the window ends" and "nothing after the post" are
/// read after quiescence instead of after a real sleep.
@Suite(.scratchDirectory)
struct CommitSignalPosterTests {
    /// Twenty-five commits of one writer inside one window post a single `storeCommitted`, and only once the window has
    /// passed in full; ten more windows later it is still the only post, and no timer is left, so a burst never floods
    /// the other process.
    @Test func commitBurstPostsOneSignalAfterOneManualWindow() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let feed = ChangeFeed()
        let writer = try await fixture.writer(feed: feed)
        let time = ManualTimeSource()
        let signals = PostedSignals()
        let poster = CommitSignalPoster(feed: feed, signals: signals, account: fixture.account, clock: .continuous(of: time.timeSource))
        let running = time.activity.root("test.poster") { await poster.run() }
        await time.settle()
        for index in 0..<25 {
            try await writer.insertProbe(label: "burst \(index)")
        }
        await time.settle()
        let window = time.nextDeadline?.after
        let afterTheBurst = signals.posted

        // Act
        await time.advance(by: CommitSignalPoster.window - .nanoseconds(1))
        let beforeTheWindowEnds = signals.posted
        await time.advance(by: .nanoseconds(1))
        let atTheWindowEnd = signals.posted
        await time.advance(by: CommitSignalPoster.window * 10)
        let tenWindowsLater = signals.posted
        running.cancel()
        await running.value

        // Assert
        #expect(window == CommitSignalPoster.window)
        #expect(afterTheBurst.isEmpty)
        #expect(beforeTheWindowEnds.isEmpty)
        #expect(atTheWindowEnd == [.storeCommitted(fixture.account)])
        #expect(tenWindowsLater == [.storeCommitted(fixture.account)])
        #expect(time.sleeperCount == 0)
    }

    /// A bookkeeping commit marks no input kind but still moves the store's version, so it still posts
    /// `storeCommitted` once its window has passed: a process that only reads must learn of every version change.
    @Test func bookkeepingCommitPostsTheSignalAfterOneManualWindow() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let feed = ChangeFeed()
        let writer = try await fixture.writer(feed: feed)
        let time = ManualTimeSource()
        let signals = PostedSignals()
        let poster = CommitSignalPoster(feed: feed, signals: signals, account: fixture.account, clock: .continuous(of: time.timeSource))
        let running = time.activity.root("test.poster") { await poster.run() }
        await time.settle()

        // Act
        let record = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) { txn throws(StoreFailure) in
            try txn.execute(ProbeInsert.item, Parameters("!r:example.org", "bookkeeping", Int64(1)), effect: .bookkeeping)
        }.record
        await time.settle()
        let beforeTheWindowEnds = signals.posted
        await time.advance(by: CommitSignalPoster.window)
        let atTheWindowEnd = signals.posted
        running.cancel()
        await running.value

        // Assert
        #expect(record.changes.isEmpty)
        #expect(beforeTheWindowEnds.isEmpty)
        #expect(atTheWindowEnd == [.storeCommitted(fixture.account)])
        #expect(time.sleeperCount == 0)
    }
}

/// Process signals that record every post and deliver nothing.
private final class PostedSignals: ProcessSignals {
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
