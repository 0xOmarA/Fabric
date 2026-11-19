import AppKit
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A place Back returns to (`expectReadingPlace(_:)`) opens where the person was reading even when the timeline draws a
/// frame before the store answered with the conversation's rows: that frame shows no rows, and the place waits for the
/// first update that does. The order is forced: the frame runs at once after the conversation is shown, before any row
/// was read.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ReadingPlaceReturnTests {
    /// The conversation, whose forty messages `TimelineTableTests.messages(_:)` writes.
    static let room = TimelineTableTests.room

    @Test func aPlaceSurvivesAFrameBeforeTheRowsArrive() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Table", members: [ListsStore.alice])
        try await store.sync(TimelineTableTests.messages(40))
        let window = TimelineWindow(store: store)
        _ = await window.show(Self.room)
        let timeline = window.timeline
        timeline.scrollView.contentView.scroll(to: NSPoint(x: 0, y: timeline.table.rect(ofRow: 12).minY + 7))
        timeline.scrollView.reflectScrolledClipView(timeline.scrollView.contentView)
        window.layout()
        let place = try #require(timeline.readingPlace())
        let event = try #require(place.event)
        let returning = window.model(of: Self.room, anchor: .around(event))

        // Act
        timeline.expectReadingPlace(place)
        timeline.show(returning, history: window.pagination)
        window.frames.refresh()
        let rowsAtTheFirstFrame = timeline.displayed.count
        await window.run { !timeline.displayed.isEmpty }
        await window.run { returning.rows.count >= 40 }
        let landed = try #require(timeline.readingPlace())
        window.close()
        await store.release()

        // Assert
        #expect(rowsAtTheFirstFrame == 0, "the frame ran before the rows were read")
        #expect(landed.anchors.first?.row == place.anchors.first?.row, "landed on \(String(describing: landed.anchors.first)), was \(String(describing: place.anchors.first))")
        #expect(abs((landed.anchors.first?.offset ?? .infinity) - (place.anchors.first?.offset ?? 0)) < 0.5)
    }
}
