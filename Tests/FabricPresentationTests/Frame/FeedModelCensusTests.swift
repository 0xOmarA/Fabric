import FabricCore
import FabricPresentation
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// A model built over an account's change feed counts its tasks in the feed's census, its composition's (backbone 6.4,
/// CR-W13-70): the window's models receive no census of their own, so the feed carries it to them.
@MainActor
@Suite(.scratchDirectory)
struct FeedModelCensusTests {
    /// A started live query over a feed counted in a census shows there its listener task in `tasks.modelTasks` and its
    /// subscription in `feed.subscribers`; once the query goes, its subscription leaves the count.
    @Test func liveQueryCountsItsListenerAndSubscriptionInTheFeedCensus() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let census = ResourceCensus.standalone()
        let feed = ChangeFeed(census: census)
        let frames = TestFrames()
        var query: LiveQuery<RoomListDefinition>? = LiveQuery(
            definition: RoomListDefinition(own: PresentationStore.own),
            parameters: RoomListParameters(filter: .all, rows: .roomListFirstPage, locale: Locale(identifier: "en_US_POSIX")), reader: store.readers,
            feed: feed, scheduler: frames)

        // Act
        query?.start { _ in }
        await frames.run { query?.statistics.applications == 1 }
        await query?.untilRunning(atMost: 1)
        let running = census.snapshot()
        query = nil
        let gone = census.snapshot()

        // Assert
        #expect(running[.live(CensusName("tasks.modelTasks"))] == 1)
        #expect(running[.live(CensusName("feed.subscribers"))] == 1)
        #expect(gone[.live(CensusName("feed.subscribers"))] == 0)
        await store.release()
    }
}
