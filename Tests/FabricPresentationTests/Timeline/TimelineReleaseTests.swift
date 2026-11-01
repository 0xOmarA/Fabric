import FabricCore
import FabricPresentation
import FabricStore
import FabricTestScratchTesting
import FabricTextLayout
import Foundation
import Testing

/// Memory proportional to what is shown, not to the account (C77; ES 1.8.5, 2.1): opening and closing rooms leaves no
/// per-room objects behind and every layout cache at its room bound.
///
/// Weaker oracle: the bound is checked by exact counts (every model released, every change-feed subscription gone,
/// each cache holding exactly its room limit), never by the process footprint, which other tests running in the same
/// process would disturb; ES-B13 measures the footprint of the bundled app. Twelve rooms are two more than the largest
/// room bound (`HeightCache.rooms`), so every cache must have evicted; they are seeded in one commit.
@MainActor
@Suite(.scratchDirectory)
struct TimelineReleaseTests {
    /// The rooms opened.
    static let rooms = (0..<12).map { try! RoomId("!release\($0):example.org") }
    /// The messages of each room.
    static let messagesPerRoom = 3

    /// Twelve rooms, each opened, read, its rows measured at 600 pt and typeset, and closed in turn: afterwards no
    /// timeline model survives, the change feed has exactly the subscriptions it had before, the warm windows hold the
    /// last five rooms, the height cache the last ten with every row of each, and the prepared lines the last five,
    /// within their byte budget.
    ///
    /// A query whose read ended after its room's first application has asked for a frame, and a frame scheduler holds
    /// the queries that asked until that frame runs (FabricUI's display link does too). Opening the next room runs it;
    /// after the last room the test runs that one frame itself, so what it counts no longer depends on whether a read
    /// was still in flight when the room closed.
    @Test func closingTwelveTimelinesReleasesEveryModelAndKeepsEachCacheAtItsRoomBound() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.joinAll(Self.rooms, members: [PresentationStore.alice])
        try await store.sync(
            Self.rooms.enumerated().flatMap { index, room in
                (0..<Self.messagesPerRoom).map { TestMessage("$r\(index)m\($0)", in: room, body: "message \($0) of room \(index)") }
            })
        let frames = TestFrames()
        let warm = WarmTimelines()
        let measurer = RowMeasurer(heights: HeightCache(), prepared: PreparedTextCache())
        let context = store.timelineContext(frames: frames, warm: warm)
        let width = try LayoutWidth(points: 600)
        let baselineSubscriptions = store.feed.subscriberCount
        var released: [WeakTimeline] = []
        var measuredRows = 0
        var preparedRows = 0

        // Act
        for room in Self.rooms {
            var model: TimelineModel? = TimelineModel(context: context, room: room, thread: .main)
            await frames.run { model?.statistics.applications == 1 }
            if let open = model {
                measuredRows += await measurer.measure(open.rows, in: open.key, width: width, style: .standard).count
                preparedRows += await measurer.prepare(open.rows, in: open.key, width: width, style: .standard)
                released.append(WeakTimeline(open))
            }
            model = nil
        }
        frames.tick()

        // Assert
        #expect(released.count == Self.rooms.count)
        #expect(released.allSatisfy { $0.model == nil })
        #expect(store.feed.subscriberCount == baselineSubscriptions)
        #expect(measuredRows == Self.rooms.count * Self.messagesPerRoom)
        #expect(preparedRows == Self.rooms.count * Self.messagesPerRoom)
        #expect(warm.roomCount == WarmTimelines.rooms)
        #expect(warm.itemCount <= WarmTimelines.rooms * TimelineRows.maximum.value)
        #expect(measurer.heights.roomCount == HeightCache.rooms)
        #expect(measurer.heights.entryCount == HeightCache.rooms * Self.messagesPerRoom)
        #expect(measurer.prepared.roomCount == PreparedTextCache.rooms)
        #expect(measurer.prepared.bytes > 0)
        #expect(measurer.prepared.bytes <= PreparedTextCache.byteBudget)
        await store.release()
    }
}

/// A weak reference to a timeline model, to prove it was released.
@MainActor
final class WeakTimeline {
    /// The model, while something else holds it.
    weak var model: TimelineModel?

    /// A reference to `model`.
    init(_ model: TimelineModel) {
        self.model = model
    }
}
