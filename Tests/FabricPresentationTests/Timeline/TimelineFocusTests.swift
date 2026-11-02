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
@Suite(.scratchDirectory)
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

    /// Focusing on a message the store has not placed asks DC to place it, once: a commit that arrives while the
    /// request is in flight is read in a frame of its own and asks nothing more, and the island the answer commits
    /// shows with the message. Every ask is a task the model owns until DC answers, so the task count after the
    /// unrelated commit's frame tells at once whether that read asked again.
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
        let tasksAsking = model.runningTasks
        try await store.sync([TestMessage("$newer", in: Self.room, body: "still newer", at: Self.day + 10_000)])
        await frames.run { model.statistics.applications == 3 }
        let tasksAfterCommit = model.runningTasks
        let demandsAfterCommit = pagination.demands
        try await store.island(Self.islandMessages, in: Self.room, focus: "$old", start: "t-start", end: "t-end")
        await frames.run { Self.events(in: model.rows).contains(old) }
        pagination.releaseAll(with: .nothingToFill)
        let after = Self.events(in: model.rows)

        // Assert
        #expect(before.isEmpty)
        #expect(tasksAfterCommit == tasksAsking)
        #expect(demandsAfterCommit == [.focus(Self.room, old)])
        #expect(pagination.demands == [.focus(Self.room, old)])
        #expect(after == [try EventId("$before"), try EventId("$old"), try EventId("$after")])
        await store.release()
    }

    /// DC answers that the focused message is not found: the commits that follow ask nothing more, while `refresh()`
    /// and focusing again on the same message each ask once more (DC 7.5: asked once per focus, never by every
    /// commit). The failed request's task ends before the commit: the test waits, through the model's observation
    /// callbacks, for the focus to read `notFound`, which the request's task sets in the same main-actor step in which
    /// it returns, so the model's task count after the commit's frame is its listeners alone unless that read asked
    /// again.
    @Test func failedFocusIsAskedAgainOnlyByRefreshOrRefocusNotByCommits() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Focus", members: [PresentationStore.alice])
        try await store.syncLimited([TestMessage("$new", in: Self.room, body: "newest", at: Self.day + 9_000)], prevBatch: "t-main")
        let frames = TestFrames()
        let pagination = RecordingPagination()
        let model = TimelineModel(context: store.timelineContext(frames: frames, pagination: pagination), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        let listening = model.runningTasks
        let old = try EventId("$old")
        model.focus(on: old)
        await frames.run { model.statistics.applications == 2 }
        await pagination.untilWaiting()
        let tasksAsking = model.runningTasks
        pagination.releaseAll(with: .focused(.notFound))
        await untilObserved { model.focus == .notFound(old) }

        // Act
        try await store.sync([TestMessage("$newer", in: Self.room, body: "still newer", at: Self.day + 10_000)])
        await frames.run { model.statistics.applications == 3 }
        let tasksAfterCommit = model.runningTasks
        let demandsAfterCommit = pagination.demands
        model.refresh()
        await frames.run { model.statistics.applications == 4 }
        await pagination.untilWaiting()
        let demandsAfterRefresh = pagination.demands
        pagination.releaseAll(with: .focused(.notFound))
        await untilObserved { model.focus == .notFound(old) }
        model.focus(on: old)
        await frames.run { model.statistics.applications == 5 }
        await pagination.untilWaiting()
        pagination.releaseAll(with: .focused(.notFound))

        // Assert
        #expect(tasksAsking == listening + 1)
        #expect(tasksAfterCommit == listening)
        #expect(demandsAfterCommit == [.focus(Self.room, old)])
        #expect(demandsAfterRefresh == [.focus(Self.room, old), .focus(Self.room, old)])
        #expect(pagination.demands == [.focus(Self.room, old), .focus(Self.room, old), .focus(Self.room, old)])
        await store.release()
    }

    /// A focus naming a message of another room shows nothing of that room and asks DC for the event in the room
    /// focused, where a server answers that it is not there. The room focused has its own `main` messages and an
    /// island, so the window does look the event up among the room's sequences, which must not find the other room's.
    @Test func focusOnEventOfAnotherRoomShowsNoneOfItsRows() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Focus", members: [PresentationStore.alice])
        try await store.syncLimited([TestMessage("$new", in: Self.room, body: "newest", at: Self.day + 9_000)], prevBatch: "t-main")
        try await store.island(Self.islandMessages, in: Self.room, focus: "$old", start: "t-start", end: "t-end")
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
