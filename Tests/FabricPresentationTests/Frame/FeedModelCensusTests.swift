import FabricCore
import FabricPresentation
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// A model built over an account's change feed counts its tasks in the feed's census, its composition's (backbone 6.4,
/// CR-W13-70): the window's models receive no census of their own, so the feed carries it to them. A model's own task
/// root counts there besides its live queries', and once the model is gone its tasks return and the count falls back,
/// which the tests await on the counter itself (`LiveCounter.untilLive(atMost:)`), never by yielding.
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

    /// A room list over a feed counted in a census counts two model tasks there once its first page is shown: its rows
    /// query's listener and its own freshness listener. Once the model is gone, both tasks return and the count is back
    /// at zero.
    @Test func roomListModelCountsItsOwnTaskBesidesItsQuerysInTheFeedCensus() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let census = ResourceCensus.standalone()
        let tasks = census.counter(CensusName("tasks.modelTasks"))
        let frames = TestFrames()
        var list: RoomListModel? = RoomListModel(
            own: PresentationStore.own, reader: store.readers, feed: ChangeFeed(census: census), scheduler: frames, freshness: FreshnessBoard(),
            locale: Locale(identifier: "en_US_POSIX"))

        // Act
        await frames.run { list?.statistics.applications == 1 }
        let running = tasks.current
        list = nil
        let end = await tasks.untilLive(atMost: 0)

        // Assert
        #expect(running == 2)
        #expect(end == .reached)
        #expect(tasks.current == 0)
        await store.release()
    }

    /// A timeline over a feed counted in a census counts six model tasks there once its rows and its room capabilities
    /// are shown and the view said its rows are on screen: its own echo and freshness listeners, its rows query's
    /// listener and its capabilities query's, and the listeners of its conversation intro (DESIGN 3.8.1) and of its trust
    /// statement (3.11.8), which start only then (ES-B3); who has seen a message is read when its menu opens, by no listener. Once the model is gone,
    /// every one returns and the count is back at zero.
    @Test func timelineModelCountsItsOwnTasksBesidesItsQueriesInTheFeedCensus() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let room = try RoomId("!census:example.org")
        try await store.joinAll([room], members: [PresentationStore.alice])
        try await store.sync([TestMessage("$census", in: room, body: "counted")])
        let census = ResourceCensus.standalone()
        let tasks = census.counter(CensusName("tasks.modelTasks"))
        let frames = TestFrames()
        var model: TimelineModel? = TimelineModel(
            context: store.timelineContext(frames: frames, feed: ChangeFeed(census: census)), room: room, thread: .main)

        // Act
        await frames.run { model?.statistics.applications == 1 && model?.roomCapabilities.statistics.applications == 1 }
        let beforeRowsShown = tasks.current
        model?.rowsShown()
        let running = tasks.current
        model = nil
        let end = await tasks.untilLive(atMost: 0)

        // Assert
        #expect(beforeRowsShown == 4)
        #expect(running == 6)
        #expect(end == .reached)
        #expect(tasks.current == 0)
        await store.release()
    }
}
