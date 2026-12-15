import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
@testable import FabricUI
import Foundation
import Testing

/// What a message from someone else and the Unread filter do to the conversation list, frame by frame (the owner's
/// report of 2026-11-18, "the app seems to be full of these flickers"): an arriving message changes its own row only,
/// no other row is remade, configured again or drawn differently in any frame; the Unread filter takes the read rows
/// away in one update, the rows it keeps keep their views, and no frame shows an empty list.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SidebarUpdatesKeepRowsTests {
    /// A visit to the other rail view should not destroy the whole pool of sidebar rows.
    @Test func roundTripToDirectMessagesReusesRoomViews() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await RoomListReorderTests.tenRooms(in: store)
        let rooms = RoomListReorderTests.rooms
        let direct = rooms.suffix(4).map { "\"\($0.rawValue)\"" }.joined(separator: ",")
        try await store.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:example.org":[\#(direct)]}"#)
        let window = RoomListWindow(store: store)
        await window.run { window.shownRooms.count == rooms.count && window.scheduler.state == .paused }
        var original: [RoomListRowView] = []
        window.list.table.enumerateAvailableRowViews { view, _ in
            if let row = view as? RoomListRowView { original.append(row) }
        }

        // Act
        window.model.setFilter(.people)
        await window.run { window.list.scope == .directMessages && window.scheduler.state == .paused }

        // Assert
        #expect(window.shownRooms == Array(rooms.suffix(4).reversed()))
        window.model.setFilter(.all)
        await window.run { window.list.scope == .account && window.scheduler.state == .paused }
        let visible = Self.views(of: window)
        #expect(Set(window.shownRooms) == Set(rooms))
        #expect(!visible.isEmpty)
        #expect(!Set(original.map(ObjectIdentifier.init)).isDisjoint(with: visible.values.map(\.0)))
        window.close()
        await store.release()
    }

    /// Alice writes in the sixth of ten conversations, not the one shown: its row takes the unread look and every
    /// other row keeps its view, its configuration and its pixels in every frame.
    @Test func aMessageArrivingTouchesNoOtherRow() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await RoomListReorderTests.tenRooms(in: store)
        let window = RoomListWindow(store: store)
        await window.run { window.shownRooms.count == 10 && window.scheduler.state == .paused }
        window.list.select(window.shownRooms[0])
        await window.run { window.scheduler.state == .paused }
        let arrived = window.shownRooms[5]
        let probe = SidebarSendKeepsRowsTests.probe(of: window)
        let start = probe.shot()
        let initial = window.list.displayed.first { $0.id == arrived }

        // Act
        try await store.sync([ListsMessage("$arrived", in: arrived, from: ListsStore.alice, body: "news", at: 1_700_000_100_000 + 2_000_000)])
        var before = start
        var findings: [String] = []
        var frames = 0
        let shows = { window.list.displayed.first { $0.id == arrived } != initial }
        while frames < 40, !(shows() && window.scheduler.state == .paused) {
            await window.frames.untilRunning()
            window.frames.refresh()
            window.window.layoutIfNeeded()
            frames += 1
            let after = probe.shot()
            findings += probe.changes(from: before, to: after, exempt: [AnyHashable(arrived)]).map { "frame \(frames): \($0)" }
            before = after
        }
        window.close()
        await store.release()

        // Assert
        #expect(shows())
        #expect(start.shown.count > 5)
        #expect(findings.isEmpty, "\(findings)")
    }

    /// Ten conversations the account wrote in last, then Alice writes in two of them, and the Unread filter: in every
    /// frame the list shows rows (never none), the update takes the read rows away at once, and the rows it keeps keep
    /// their views. A kept row may be configured again: its avatar and words stay as they were (`RoomListRowView`
    /// reloads its picture only when the conversation's picture changed), so nothing it draws changes.
    @Test func theUnreadFilterKeepsTheRowsItKeepsAndNeverShowsAnEmptyList() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await RoomListReorderTests.tenRooms(in: store)
        let window = RoomListWindow(store: store)
        await window.run { window.shownRooms.count == 10 && window.scheduler.state == .paused }
        let unread = [window.shownRooms[2], window.shownRooms[6]]
        try await store.sync(window.shownRooms.enumerated().map { index, room in
            ListsMessage("$mine\(index)", in: room, from: ListsStore.me, body: "mine \(index)", at: 1_700_000_100_000 + 1_000_000 + Int64(index) * 1_000)
        })
        try await store.sync(unread.enumerated().map { index, room in
            ListsMessage("$unread\(index)", in: room, from: ListsStore.alice, body: "unread \(index)", at: 1_700_000_100_000 + 2_000_000 + Int64(index) * 1_000)
        })
        await window.run { window.scheduler.state == .paused }
        let badges = window.list.displayed.filter { unread.contains($0.id) }.map(\.badge)
        let views = Self.views(of: window)

        // Act
        window.list.setFilter(SidebarFilter(unread: true))
        window.window.layoutIfNeeded()
        var counts = [window.list.table.numberOfRows]
        var frames = 0
        while frames < 40, !(Set(Self.rooms(of: window)) == Set(unread) && window.scheduler.state == .paused) {
            await window.frames.untilRunning()
            window.frames.refresh()
            window.window.layoutIfNeeded()
            frames += 1
            counts.append(window.list.table.numberOfRows)
        }
        let after = Self.views(of: window)
        let shown = Self.rooms(of: window)
        window.close()
        await store.release()

        // Assert
        #expect(badges.allSatisfy { $0 != .none && $0 != .notCounted }, "\(badges)")
        #expect(Set(shown) == Set(unread), "\(shown)")
        #expect(!counts.contains(0), "rows per frame: \(counts)")
        let viewed = unread.filter { views[$0] != nil }
        #expect(!viewed.isEmpty, "no unread row had a view before the filter: \(views)")
        #expect(viewed.allSatisfy { after[$0]?.0 == views[$0]?.0 }, "views before \(views), after \(after)")
    }

    /// The conversations of the rows `window`'s list shows, in order.
    static func rooms(of window: RoomListWindow) -> [RoomId] {
        (0..<window.list.table.numberOfRows).compactMap { window.list.room(atRow: $0) }
    }

    /// The room rows of `window`'s list that have a view: the view and how many times it was configured.
    static func views(of window: RoomListWindow) -> [RoomId: (ObjectIdentifier, Int)] {
        var views: [RoomId: (ObjectIdentifier, Int)] = [:]
        window.list.table.enumerateAvailableRowViews { view, _ in
            guard let row = view as? RoomListRowView, let item = row.item else {
                return
            }
            views[item.id] = (ObjectIdentifier(row), row.configurationCount)
        }
        return views
    }
}
