import FabricCore
import FabricPresentation
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// With the room list and one room open and idle, what the interface holds follows what is shown, not the account's
/// size (ES-B13 `app.memory`, C77; ES 1.8.5, 2.1), as exact counts: the list's rows, the timeline's window, the models'
/// tasks and change-feed subscriptions, and the reads each model made to show them are the same for an account three
/// times larger. It replaces the process footprint read with a thousand rooms open (`TimelineBudgetTests`), which
/// other tests running in the same process disturbed; the bundled app's footprint stays a report.
@MainActor
@Suite(.scratchDirectory)
struct TimelineIdleHoldingTests {
    /// Accounts of 62 rooms with 110 messages in the open room and of 186 rooms with 330, every other room holding one
    /// message: both list a first page of 60 rooms and open a window of 100 items (one page), with 8 model tasks (the
    /// list's 2 and the timeline's 6, `FeedModelCensusTests`) and 6 feed subscriptions (the list's rows query, the
    /// timeline's rows and capabilities queries, its echo listener, its intro's listener and its trust statement's
    /// listener), every rows query having
    /// read once, and both readings are equal.
    @Test func idleListAndTimelineHoldOnePageEachForAnAccountThreeTimesLarger() async throws {
        // Arrange
        let accounts = [IdleAccount(rooms: 62, openRoomMessages: 110), IdleAccount(rooms: 186, openRoomMessages: 330)]

        // Act
        var readings: [IdleReading] = []
        for account in accounts {
            readings.append(try await Self.idle(account))
        }

        // Assert
        let expected = IdleReading(
            listItems: RoomListModel.pageRows, timelineItems: TimelineRows.page.value, modelTasks: 8, feedSubscribers: 6, listReads: 1,
            timelineReads: 1)
        #expect(readings == [expected, expected])
    }

    /// Seeds `account`, opens the room list and the busiest room until each has applied its first read and the view
    /// said the timeline's rows are on screen (its intro and trust listeners start then), and reads what they hold.
    private static func idle(_ account: IdleAccount) async throws -> IdleReading {
        let store = try await PresentationStore.make()
        let rooms = try (0..<account.rooms).map { try RoomId("!idle\($0):example.org") }
        try await store.joinAll(rooms, members: [PresentationStore.alice])
        let open = rooms[0]
        let others = rooms.dropFirst().map { room in
            TestMessage("$\(room.rawValue.dropFirst().prefix { $0 != ":" })m", in: room, body: "message")
        }
        let busy = (0..<account.openRoomMessages).map { TestMessage("$openm\($0)", in: open, body: "message \($0)", at: 1_700_000_200_000 + Int64($0)) }
        try await store.sync(others + busy)
        let census = ResourceCensus.standalone()
        let feed = ChangeFeed(census: census)
        let frames = TestFrames()
        let list = RoomListModel(
            own: PresentationStore.own, reader: store.readers, feed: feed, scheduler: frames, freshness: FreshnessBoard(),
            locale: Locale(identifier: "en_US_POSIX"))
        let timeline = TimelineModel(context: store.timelineContext(frames: frames, feed: feed), room: open, thread: .main)
        await frames.run {
            list.statistics.applications == 1 && timeline.statistics.applications == 1 && timeline.roomCapabilities.statistics.applications == 1
        }
        timeline.rowsShown()
        let snapshot = census.snapshot()
        let reading = IdleReading(
            listItems: list.content.items.count, timelineItems: timeline.rows.count { Self.isItem($0.id) }, modelTasks: snapshot[.live(CensusName("tasks.modelTasks"))],
            feedSubscribers: snapshot[.live(CensusName("feed.subscribers"))], listReads: list.statistics.readsStarted,
            timelineReads: timeline.statistics.readsStarted)
        await store.release()
        return reading
    }

    /// Whether `row` is one of DC's items rather than a row presentation derives.
    private static func isItem(_ row: TimelineRowID) -> Bool {
        if case .item = row {
            return true
        }
        return false
    }
}

/// The size of one seeded account.
private struct IdleAccount {
    /// Joined rooms.
    let rooms: Int
    /// Messages in the room that is opened.
    let openRoomMessages: Int
}

/// What the idle list and timeline hold.
private struct IdleReading: Equatable {
    /// Rooms the list holds.
    let listItems: Int
    /// Stored items the timeline's window holds (its day separators aside).
    let timelineItems: Int
    /// Live model tasks in the feed's census.
    let modelTasks: Int
    /// Live change-feed subscriptions.
    let feedSubscribers: Int
    /// Reads the list's rows query started.
    let listReads: Int
    /// Reads the timeline's rows query started.
    let timelineReads: Int
}
