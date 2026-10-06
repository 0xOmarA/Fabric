import FabricCore
import FabricPresentation
import FabricStore
import FabricTestScratchTesting
import FabricTextLayout
import Foundation
import Testing

/// Memory proportional to what is shown, not to the account (C77; ES 1.8.5, 2.1): opening and closing rooms leaves
/// no per-room objects behind and every cache within its fixed bound.
///
/// Weaker oracle: the bound is checked structurally (every model released, every change-feed subscription and task
/// gone, each cache at or under its room and byte limits) rather than by the process footprint, which other tests
/// running in parallel in the same process would disturb; ES-B13 measures the footprint of the bundled app.
@MainActor
@Suite(.scratchDirectory, .timeLimit(.minutes(2)))
struct TimelineFootprintTests {
    /// One hundred rooms, each opened, read, measured at 600 pt, its last ten rows typeset, and closed in turn:
    /// afterwards no timeline model survives, the change feed has exactly the subscriptions it had before, the warm
    /// windows hold the last five rooms, the height cache the last ten, and the prepared lines the last five within
    /// their byte budget.
    @Test func openingAndClosing100RoomsReturnsToBaselineFootprint() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let rooms = try (0..<100).map { try RoomId("!footprint\($0):example.org") }
        for (index, room) in rooms.enumerated() {
            try await store.join(room, name: "Room \(index)", members: [PresentationStore.alice])
            try await store.sync((0..<20).map { TestMessage("$r\(index)m\($0)", in: room, body: "message \($0) of room \(index)") })
        }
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
        for room in rooms {
            var model: TimelineModel? = TimelineModel(context: context, room: room, thread: .main)
            await frames.run { model?.statistics.applications == 1 }
            if let open = model {
                measuredRows += await measurer.measure(open.rows, in: open.key, width: width, style: .standard).count
                preparedRows += await measurer.prepare(Array(open.rows.suffix(10)), in: open.key, width: width, style: .standard)
                released.append(WeakTimeline(open))
            }
            model = nil
        }

        // Assert
        #expect(released.count == 100)
        #expect(released.allSatisfy { $0.model == nil })
        #expect(store.feed.subscriberCount == baselineSubscriptions)
        #expect(measuredRows == 2_000)
        #expect(preparedRows == 1_000)
        #expect(warm.roomCount == WarmTimelines.rooms)
        #expect(warm.itemCount <= WarmTimelines.rooms * TimelineRows.maximum.value)
        #expect(measurer.heights.roomCount == HeightCache.rooms)
        #expect(measurer.heights.entryCount == HeightCache.rooms * 20)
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
