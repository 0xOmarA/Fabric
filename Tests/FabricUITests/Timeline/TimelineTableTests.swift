import AppKit
import FabricCore
import FabricPresentation
import FabricStore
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

    /// The count part of ES-B11: once an open room is shown, traffic in another room costs its timeline no update,
    /// the window's display link stays paused, and no row layer carries a Core Animation animation.
    @Test func trafficElsewhereLeavesTheOpenTimelineIdle() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let other = try RoomId("!other:example.org")
        try await store.join(Self.room, name: "Open", members: [ListsStore.alice])
        try await store.join(other, name: "Busy", members: [ListsStore.alice])
        try await store.sync(Self.messages(30))
        let window = TimelineWindow(store: store)
        let model = await window.show(Self.room)
        await window.run { window.scheduler.state == .paused }
        let applications = window.timeline.statistics.applications
        let drained = model.statistics.recordsDrained
        let feed = store.feed.subscribeToEveryCommit()

        // Act
        for index in 0..<20 {
            try await store.sync([ListsMessage("$busy\(index)", in: other, body: "busy \(index)", at: 1_700_000_500_000 + Int64(index))])
        }
        await window.run { model.statistics.recordsDrained >= drained + 20 && window.scheduler.state == .paused }
        let commits = feed.drain().count
        let animated = window.rowViews().values.filter { !($0.layer?.animationKeys() ?? []).isEmpty }.count

        // Assert
        #expect(commits == 20)
        #expect(model.statistics.recordsDrained == drained + 20)
        #expect(window.timeline.statistics.applications == applications)
        #expect(window.scheduler.state == .paused)
        #expect(animated == 0)
        window.close()
        await store.release()
    }
}
