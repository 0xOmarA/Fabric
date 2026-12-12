import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricTestTime
import Testing

@testable import FabricUI

/// The transcript while a conversation's first read is under way (the owner's report of 2026-11-22: "some direct
/// messages open completely empty, with no sign that anything is loading"; the store's readers were busy with the
/// history sync): it draws its load state's waiting line (`TranscriptLoadState`) from the first frame of a window with no
/// motion delay, never an empty pane, and the rows replace it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct TranscriptLoadingTests {
    /// The room.
    static let room = try! RoomId("!loading:example.org")

    /// A frame drawn before the model's first read was applied shows the waiting line and no row; once the rows are read
    /// the line is gone.
    @Test func aConversationWhoseFirstReadIsUnderWayDrawsItsWaitingLine() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Loading", members: [ListsStore.alice])
        try await store.sync([ListsMessage("$one", in: Self.room, from: ListsStore.alice, body: "one", at: 1_700_000_100_000)])
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room)

        // Act
        window.timeline.show(model, history: window.pagination)
        window.timeline.frame(FrameTick(number: 1))
        let readUnderWay = if case .loading = model.content { true } else { false }
        let drawnWhileReading = (window.timeline.drawsLoading, window.timeline.displayed.count)
        await window.run { !window.timeline.displayed.isEmpty }
        let drawnAfter = window.timeline.drawsLoading
        window.close()
        await store.release()

        // Assert
        #expect(readUnderWay)
        #expect(drawnWhileReading.0)
        #expect(drawnWhileReading.1 == 0)
        #expect(!drawnAfter)
    }

    /// A short room can display its messages while history is still loading above them. The delay belongs
    /// to that first gap only and expires even when the server does not send another update.
    @Test func openingGapWaitsForTheLoadingDelay() async throws {
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Loading", members: [ListsStore.alice])
        try await store.syncLimited(
            [ListsMessage("$latest", in: Self.room, from: ListsStore.alice, body: "latest", at: 1_700_000_100_000)],
            prevBatch: "older")
        let window = TimelineWindow(store: store, manualMotion: true)
        let timeline = window.timeline
        let model = window.model(of: Self.room)
        timeline.show(model, history: window.pagination, showsOpeningIndicator: false)
        await window.run { !timeline.displayed.isEmpty }
        let first = try #require(timeline.displayed.first)
        #expect(timeline.rowContext.deferredLoadingGap != nil)
        #expect(TimelineViewController.messageRowCount(of: timeline.displayed) == 1)
        await window.time.advance(by: MotionToken.loadingDelay.duration)
        await window.run { timeline.rowContext.deferredLoadingGap == nil }
        #expect(timeline.displayed.first?.id == first.id)
        #expect(TimelineViewController.messageRowCount(of: timeline.displayed) == 1)
        window.close()
        await store.release()
    }
}
