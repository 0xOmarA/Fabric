import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Observation
import Testing

/// The transcript controller's own states (DESIGN C45, C62): the jump pill counts messages that arrive below a list
/// scrolled away from the live end, hides at the live end and with another room, and never counts a page of history
/// loaded forward; day dividers follow the current day.
@MainActor
@Suite(.scratchDirectory)
struct TranscriptControllerTests {
    /// Scrolled to the top of a room, three messages from Alice arriving show the pill with 3; scrolling back to the
    /// live end hides it; scrolled away again, one more arriving shows 1, and opening another room hides it and forgets
    /// the count.
    @Test func jumpPillsFollowTheScrollState() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!pill:example.org")
        let other = try RoomId("!quiet:example.org")
        try await store.join(room, name: "Pill", members: [ListsStore.alice])
        try await store.join(other, name: "Quiet", members: [ListsStore.alice])
        try await TimelineWorkTests.fill(room, with: 120, in: store)
        try await store.sync(TimelineWorkTests.messages(3, in: other))
        let window = TimelineWindow(store: store)
        _ = await window.show(room)
        let clip = try #require(window.timeline.view.subviews.compactMap { $0 as? NSScrollView }.first).contentView

        // Act
        clip.scroll(to: .zero)
        window.layout()
        try await Self.arrive(["$a1", "$a2", "$a3"], in: room, store: store, window: window)
        let whileAway = window.timeline.jumpPillCount
        clip.scroll(to: NSPoint(x: 0, y: max(window.timeline.table.bounds.height - clip.bounds.height, 0)))
        window.layout()
        let atTheLiveEnd = window.timeline.jumpPillCount
        clip.scroll(to: .zero)
        window.layout()
        try await Self.arrive(["$a4"], in: room, store: store, window: window)
        let awayAgain = window.timeline.jumpPillCount
        _ = await window.show(other)
        let inTheOtherRoom = window.timeline.jumpPillCount

        // Assert
        #expect(whileAway == 3)
        #expect(atTheLiveEnd == nil)
        #expect(awayAgain == 1)
        #expect(inTheOtherRoom == nil)
        window.close()
        await store.release()
    }

    /// A window moved back into older history (600 messages: grown to 400 rows at the live end, then moved before
    /// them), scrolled to its middle, that loads forward to the live end appends the newer hundred rows, Alice's among
    /// them, and the pill stays hidden: they are history loaded forward, not messages that arrived.
    @Test func forwardPagesOfHistoryAreNotCountedAsArrivals() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!forward:example.org")
        try await store.join(room, name: "Forward", members: [ListsStore.alice])
        try await TimelineWorkTests.fill(room, with: 600, in: store)
        let window = TimelineWindow(store: store)
        let model = await window.show(room)
        for rows in [200, 300, 400] {
            model.loadOlder()
            await window.run { TimelineWorkTests.messages(in: window.timeline.displayed.map(\.id)) == rows }
        }
        let newest = TimelineRowID.item(.event(try EventId("$w599-forward")))
        model.loadOlder()
        await window.run { !window.timeline.displayed.contains { $0.id == newest } }
        let clip = try #require(window.timeline.view.subviews.compactMap { $0 as? NSScrollView }.first).contentView
        clip.scroll(to: NSPoint(x: 0, y: (window.timeline.table.bounds.height / 2).rounded()))
        window.layout()
        let startedAtTheLiveEnd = model.reachesLiveEnd

        // Act
        model.loadNewer()
        await window.run { window.timeline.displayed.contains { $0.id == newest } }

        // Assert
        #expect(!startedAtTheLiveEnd)
        #expect(model.reachesLiveEnd)
        #expect(window.timeline.jumpPillCount == nil)
        window.close()
        await store.release()
    }

    /// A day divider that says "Today" says "Yesterday" once the day reader moves to the next day: the move asks for a
    /// frame by itself, and the frame redraws the divider.
    @Test func dayDividersFollowTheCurrentDay() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!days:example.org")
        try await store.join(room, name: "Days", members: [ListsStore.alice])
        try await store.sync(TimelineWorkTests.messages(3, in: room))
        let day = SteppedDay(.known(try DayStamp(year: 2023, month: 11, day: 14)))
        let window = TimelineWindow(store: store, today: day)
        let model = await window.show(room)
        await model.readers.applied(atLeast: 1)
        await window.run { model.intro?.state != .unknown }
        await window.run { !window.frames.running }
        let before = Self.dividerWords(in: window)

        // Act
        day.current = .known(try DayStamp(year: 2023, month: 11, day: 15))
        let asked = window.frames.running
        window.frames.refresh()
        window.layout()
        let after = Self.dividerWords(in: window)

        // Assert
        #expect(before == ["Today"])
        #expect(asked)
        #expect(after == ["Yesterday"])
        window.close()
        await store.release()
    }

    /// Syncs a message from Alice for each of `ids` into `room` and runs frames until the last is on the table.
    static func arrive(_ ids: [String], in room: RoomId, store: ListsStore, window: TimelineWindow) async throws {
        try await store.sync(
            ids.enumerated().map { index, id in ListsMessage(id, in: room, from: ListsStore.alice, body: "new \(id)", at: 1_700_001_000_000 + Int64(index) * 1_000) })
        let last = try EventId(ids[ids.count - 1])
        await window.run { window.timeline.displayed.contains { $0.id == .item(.event(last)) } }
    }

    /// The words of the day dividers drawn in `window`, top to bottom.
    static func dividerWords(in window: TimelineWindow) -> [String] {
        window.rowViews().sorted { $0.key < $1.key }.compactMap { _, view in
            guard case .daySeparator? = view.item?.content else {
                return nil
            }
            return view.drawnLines.first { $0.style == .separator }?.text
        }
    }
}

/// A day reader the test moves to the next day; observable, as the composition's reader of the system's day is, so a
/// change asks the timeline for a frame.
@Observable
final class SteppedDay: TranscriptDayReading, @unchecked Sendable {
    /// The day it reads.
    var current: TranscriptToday

    /// A reader of `day`.
    init(_ day: TranscriptToday) {
        current = day
    }

    /// The day.
    func today() -> TranscriptToday {
        current
    }
}
