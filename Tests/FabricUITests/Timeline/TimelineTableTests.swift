import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Testing

/// The timeline table over a real account store (ES 1.8.5): rows measured before insertion, anchored updates, the
/// live-edge pin and the new-messages pill.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(1)))
struct TimelineTableTests {
    /// The room.
    static let room = try! RoomId("!table:example.org")

    /// Thirty messages placed `count` apart in time from `start`.
    static func messages(_ count: Int, from start: Int = 0, prefix: String = "m") -> [ListsMessage] {
        (start..<(start + count)).map { index in
            ListsMessage("$\(prefix)\(index)", in: room, body: "message number \(index)", at: 1_700_000_100_000 + Int64(index) * 1_000)
        }
    }

    /// A cold room shows every row of its window at once, pinned to the live edge, every text row measured before it
    /// was inserted and the visible rows' lines prepared.
    @Test func coldRoomShowsEveryRowPinnedToTheLiveEdgeWithMeasuredHeights() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Table", members: [ListsStore.alice])
        try await store.sync(Self.messages(30))
        let window = TimelineWindow(store: store)

        // Act
        let model = await window.show(Self.room)
        let table = window.timeline.table
        let visible = window.timeline.view.subviews.compactMap { $0 as? NSScrollView }.first?.contentView.documentVisibleRect ?? .zero
        let lastRect = table.rect(ofRow: table.numberOfRows - 1)
        let lastView = window.rowViews()[table.numberOfRows - 1]

        // Assert
        #expect(table.numberOfRows == model.rows.count)
        #expect(window.timeline.displayed.map(\.id) == model.rows.map(\.id))
        #expect(window.timeline.statistics.unmeasuredInserts == 0)
        #expect(lastRect.maxY <= visible.maxY + 1)
        #expect(lastRect.maxY >= visible.maxY - 3)
        #expect(lastView?.textView.text != nil)
        window.close()
        await store.release()
    }
}
