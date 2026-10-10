import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Event-focused windows over a real account store (DC 7.5; ES 1.8.5, 1.8.11): a window focused on an event reads the
/// event's own sequence, `main` or an island a `/context` answer or a server search left, and asks DC to place an event
/// the store lacks once, then shows the island the answer commits.
@MainActor
@Suite(.scratchDirectory, .timeLimit(.minutes(1)))
struct TimelineFocusTests {
    /// The room.
    static let room = try! RoomId("!focus:example.org")
    /// Another room.
    static let elsewhere = try! RoomId("!elsewhere:example.org")
    /// Midnight UTC of 15 November 2023, in milliseconds.
    static let day: Int64 = 1_700_006_400_000

    /// The store holds the room's newest message below a gap and, apart from it, an island around an older message:
    /// focusing on the older message shows the island's three messages and nothing of `main`, away from the live end,
    /// with no request to DC, since the event is already placed.
    @Test func focusOnIslandEventShowsTheIslandRowsWithoutAskingDC() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Focus", members: [PresentationStore.alice])
        try await store.syncLimited([TestMessage("$new", in: Self.room, body: "newest", at: Self.day + 9_000)], prevBatch: "t-main")
        try await store.island(Self.islandMessages, in: Self.room, focus: "$old", start: "t-start", end: "t-end")
        let frames = TestFrames()
        let pagination = RecordingPagination()
        let model = TimelineModel(context: store.timelineContext(frames: frames, pagination: pagination), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }

        // Act
        model.focus(on: try EventId("$old"))
        await frames.run { model.statistics.applications == 2 }
        let shown = Self.events(in: model.rows)
        let edge: LiveEdgeState? = if case .loaded(let loaded) = model.content { loaded.output.liveEdge } else { nil }

        // Assert
        #expect(shown == [try EventId("$before"), try EventId("$old"), try EventId("$after")])
        #expect(edge == .notAtLiveEnd)
        #expect(pagination.demands.isEmpty)
        await store.release()
    }

    /// Focusing on a message the store has not placed asks DC to place it, once: the island the answer commits shows
    /// with the message, and the commits that arrive while the request is in flight ask nothing more.
    @Test func focusOnUnplacedEventAsksDCOnceAndShowsTheIslandItPlaces() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Focus", members: [PresentationStore.alice])
        try await store.syncLimited([TestMessage("$new", in: Self.room, body: "newest", at: Self.day + 9_000)], prevBatch: "t-main")
        let frames = TestFrames()
        let pagination = RecordingPagination()
        let model = TimelineModel(context: store.timelineContext(frames: frames, pagination: pagination), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        let old = try EventId("$old")

        // Act
        model.focus(on: old)
        await frames.run { model.statistics.applications == 2 }
        await pagination.untilWaiting()
        let before = Self.events(in: model.rows)
        try await store.sync([TestMessage("$newer", in: Self.room, body: "still newer", at: Self.day + 10_000)])
        try await store.island(Self.islandMessages, in: Self.room, focus: "$old", start: "t-start", end: "t-end")
        await frames.run { Self.events(in: model.rows).contains(old) }
        pagination.releaseAll(with: .nothingToFill)
        let after = Self.events(in: model.rows)

        // Assert
        #expect(before.isEmpty)
        #expect(pagination.demands == [.focus(Self.room, old)])
        #expect(after == [try EventId("$before"), try EventId("$old"), try EventId("$after")])
        await store.release()
    }

    /// A focus naming a message of another room shows nothing of that room and asks DC for the event in the room
    /// focused, where a server answers that it is not there.
    @Test func focusOnEventOfAnotherRoomShowsNoneOfItsRows() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Focus", members: [PresentationStore.alice])
        try await store.join(Self.elsewhere, name: "Elsewhere", members: [PresentationStore.alice])
        try await store.sync([TestMessage("$foreign", in: Self.elsewhere, body: "not here", at: Self.day)])
        let frames = TestFrames()
        let pagination = RecordingPagination()
        let model = TimelineModel(context: store.timelineContext(frames: frames, pagination: pagination), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }

        // Act
        model.focus(on: try EventId("$foreign"))
        await frames.run { model.statistics.applications == 2 }
        await pagination.untilWaiting()
        let shown = Self.events(in: model.rows)
        pagination.releaseAll(with: .focused(.notFound))

        // Assert
        #expect(shown.isEmpty)
        #expect(pagination.demands == [.focus(Self.room, try EventId("$foreign"))])
        await store.release()
    }

    /// The account's own message in `main` sets its read position there: a window focused on an island shows no read
    /// marker, since the position's main-sequence key says nothing about the island's rows.
    @Test func islandWindowShowsNoReadMarkerOfTheMainSequence() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Focus", members: [PresentationStore.alice])
        try await store.syncLimited(
            [
                TestMessage("$mine", in: Self.room, from: PresentationStore.me, body: "read up to here", at: Self.day + 8_000),
                TestMessage("$new", in: Self.room, body: "newest", at: Self.day + 9_000),
            ], prevBatch: "t-main")
        try await store.island(Self.islandMessages, in: Self.room, focus: "$old", start: "t-start", end: "t-end")
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        let markerInMain = model.rows.contains { $0.id == .readMarker }

        // Act
        model.focus(on: try EventId("$old"))
        await frames.run { model.statistics.applications == 2 }
        let markerInIsland = model.rows.contains { $0.id == .readMarker }

        // Assert
        #expect(markerInMain)
        #expect(Self.events(in: model.rows) == [try EventId("$before"), try EventId("$old"), try EventId("$after")])
        #expect(!markerInIsland)
        await store.release()
    }

    /// The island around `$old`, oldest first.
    static let islandMessages = [
        TestMessage("$before", in: room, body: "before", at: day + 1_000),
        TestMessage("$old", in: room, body: "older", at: day + 2_000),
        TestMessage("$after", in: room, body: "after", at: day + 3_000),
    ]

    /// The events of `rows`, in order.
    static func events(in rows: [TimelineItem]) -> [EventId] {
        rows.compactMap { row -> EventId? in if case .item(.event(let event)) = row.id { event } else { nil } }
    }
}
