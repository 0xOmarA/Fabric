import FabricCore
import FabricStore
import FabricTestScratchTesting
import Testing

/// The change feed's latch (backbone 2.5, CR-W13-138): a subscriber that keeps only whether a commit it waits for came,
/// so a send's share watch held across any number of commits keeps a constant amount and leaves the feed when its holder
/// cancels it.
@Suite(.scratchDirectory)
struct CommitLatchTests {
    /// The latch stays open through the commits its test refuses, and the first one it accepts sets it and wakes its
    /// holder.
    @Test func aLatchStaysOpenUntilACommitItsTestAcceptsAndThenWakesItsHolder() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let feed = ChangeFeed()
        let latch = feed.latch { record in record.commitSeq.value > 2 }
        let writer = try await fixture.writer(feed: feed)
        try await writer.insertProbe(label: "refused 1")
        try await writer.insertProbe(label: "refused 2")
        let openBefore = latch.isSet

        // Act
        try await writer.insertProbe(label: "accepted")
        var wakeups = latch.wakeups.makeAsyncIterator()
        let woke: Void? = await wakeups.next()

        // Assert
        #expect(openBefore == false)
        #expect(latch.isSet)
        #expect(woke != nil)
    }

    /// Fifty commits arrive while a latch and a subscription are held and neither is drained: the subscription keeps all
    /// fifty records, the latch none, and both still count as subscribers.
    @Test func aLatchKeepsNoRecordAcrossFiftyCommitsWhereAnUndrainedSubscriptionKeepsEach() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let feed = ChangeFeed()
        let latch = feed.latch { _ in true }
        let subscription = feed.subscribeToEveryCommit()
        let writer = try await fixture.writer(feed: feed)

        // Act
        for index in 0..<50 {
            try await writer.insertProbe(label: "commit \(index)")
        }

        // Assert
        #expect(feed.heldRecordCount == 50)
        #expect(feed.subscriberCount == 2)
        #expect(latch.isSet)
        withExtendedLifetime(subscription) {}
    }

    /// Cancelling a latch its holder still holds leaves the feed at once (`feed.subscribers` back to zero) and ends the
    /// wakeup stream, so a wait on it ends too.
    @Test func cancellingAHeldLatchLeavesTheFeedAndEndsItsWakeups() async {
        // Arrange
        let feed = ChangeFeed()
        let latch = feed.latch { _ in true }
        let registered = feed.census.snapshot()[.live(CensusName("feed.subscribers"))]

        // Act
        latch.cancel()
        var wakeups = latch.wakeups.makeAsyncIterator()
        let woke: Void? = await wakeups.next()

        // Assert
        #expect(registered == 1)
        #expect(feed.census.snapshot()[.live(CensusName("feed.subscribers"))] == 0)
        #expect(feed.subscriberCount == 0)
        #expect(woke == nil)
    }

    /// Cancelling a subscription its holder still holds leaves the feed at once and ends its wakeups, so a loop waiting for
    /// the next commit ends without one (the sticker picker's refresh, closed before any commit came); its release later
    /// leaves nothing more, and another subscriber keeps its count.
    @Test func cancellingAHeldSubscriptionLeavesTheFeedOnceAndEndsItsWakeups() async {
        // Arrange
        let feed = ChangeFeed()
        let other = feed.subscribeToEveryCommit()
        var subscription: ChangeSubscription? = feed.subscribeToEveryCommit()
        let registered = feed.subscriberCount

        // Act
        subscription?.cancel()
        var wakeups = subscription?.wakeups.makeAsyncIterator()
        let woke: Void? = await wakeups?.next()
        let afterCancel = feed.subscriberCount
        subscription = nil
        let afterRelease = feed.census.snapshot()[.live(CensusName("feed.subscribers"))]

        // Assert
        #expect(registered == 2)
        #expect(woke == nil)
        #expect(afterCancel == 1)
        #expect(afterRelease == 1)
        withExtendedLifetime(other) {}
    }
}
