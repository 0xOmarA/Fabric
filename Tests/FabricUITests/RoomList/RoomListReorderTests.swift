import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Testing

/// The room list over a real account store (ES 1.8.4): skeleton segments render as they commit, reorders wait for a
/// focused user but never for a mouse user beyond 2 s, and selection follows the room.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomListReorderTests {
    /// The rooms used, in creation order.
    static let rooms = (0..<10).map { try! RoomId("!room\($0):example.org") }

    /// A message from Alice into `room` at `second` seconds past the base time.
    static func message(_ id: String, in room: RoomId, at second: Int64) -> ListsMessage {
        ListsMessage(id, in: room, body: "hello \(id)", at: 1_700_000_100_000 + second * 1_000)
    }

    /// Ten joined rooms with distinct message times. Home sorts these by name and DMs by recency.
    static func tenRooms(in store: ListsStore) async throws {
        try await store.joinAll(rooms.enumerated().map { ListsRoom(room: $1, name: "Room \($0)", members: [ListsStore.alice]) })
        try await store.sync(rooms.enumerated().map { message("$m\($0)", in: $1, at: Int64($0)) })
    }

    /// A store being created (`awaitingFirstSync`) commits its skeleton in two segments of three rooms, the most
    /// active first: after each commit the list shows exactly the rooms committed so far, in activity order, while its
    /// freshness is the "Loading rooms…" footer line (R2-PERFORMANCE-09; the window's footer draws it, C36).
    @Test func roomListRendersEachCommittedSkeletonSegment() async throws {
        let store = try await ListsStore.make()
        let window = RoomListWindow(store: store)
        let wording = HealthWording(server: "example.org", user: "@me:example.org")
        let footerLine = { window.list.model.flatMap { RoomListText.freshnessLine($0.standing, wording: wording)?.text } }
        await window.run { footerLine() != nil && window.scheduler.state == .paused }
        let first = Array(Self.rooms[0..<3])
        let second = Array(Self.rooms[3..<6])

        try await store.joinAll(first.enumerated().map { ListsRoom(room: $1, name: "First \($0)") })
        try await store.sync(first.enumerated().map { Self.message("$f\($0)", in: $1, at: 100 + Int64($0)) })
        await window.run { Set(window.shownRooms) == Set(first) && window.shownRooms == window.modelRooms && window.scheduler.state == .paused }
        let afterFirst = window.shownRooms
        let modelAfterFirst = window.modelRooms
        let statusAfterFirst = footerLine()
        try await store.joinAll(second.enumerated().map { ListsRoom(room: $1, name: "Second \($0)") })
        try await store.sync(second.enumerated().map { Self.message("$s\($0)", in: $1, at: Int64($0)) })
        await window.run { window.shownRooms.count == 6 && window.shownRooms == window.modelRooms && window.scheduler.state == .paused }
        let afterSecond = window.shownRooms
        let modelAfterSecond = window.modelRooms

        #expect(Set(afterFirst) == Set(first))
        #expect(afterFirst == modelAfterFirst)
        #expect(statusAfterFirst == "Loading rooms…")
        #expect(Set(afterSecond) == Set(first + second))
        #expect(afterSecond == modelAfterSecond)
        #expect(window.list.shownRooms.count == 6)
        window.close()
        await store.release()
    }

    /// A failed space read keeps the prior rooms actionable and retrying reads the requested space.
    @Test func aFailedSpaceKeepsThePriorListAndRetriesTheSpace() async throws {
        let store = try await ListsStore.make()
        let outside = try RoomId("!outside:example.org")
        let inside = try RoomId("!inside:example.org")
        let space = try RoomId("!reading:example.org")
        try await store.joinAll([
            ListsRoom(room: outside, name: "General"), ListsRoom(room: inside, name: "Reading"),
            ListsRoom(room: space, name: "Book club", kind: .space, children: [inside]),
        ])
        let reader = FailingReader(store.readers)
        let window = RoomListWindow(store: store, reader: reader)
        await window.run { Set(window.list.shownRooms) == [inside, outside] }

        reader.failing(true)
        window.model.setFilter(.space(space))
        await window.run {
            if case .failedKeeping = window.model.content { return window.scheduler.state == .paused }
            return false
        }
        let retry = try #require(window.list.scopeRetryButton)
        let before = window.list.shownRooms
        let previous = try #require(window.list.row(of: outside))
        window.list.table.selectRowIndexes(IndexSet(integer: previous), byExtendingSelection: false)
        reader.failing(false)
        retry.performClick(nil)
        await window.run { window.list.scopeRetryButton == nil && window.list.shownRooms == [inside] }
        let after = window.list.shownRooms
        let opened = window.opened
        window.close()
        await store.release()

        #expect(Set(before) == [inside, outside])
        #expect(opened.last?.room == outside)
        #expect(after == [inside])
    }

    /// A bump can only exercise the hold policy on a list sorted by activity. On Home the name-sorted
    /// list never put Room 2 first, so the next-frame check waited forever.
    private static func datedConversations(in store: ListsStore) async throws -> RoomListWindow {
        try await tenRooms(in: store)
        let direct = rooms.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
        try await store.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:example.org":[\#(direct)]}"#)
        let window = RoomListWindow(store: store)
        window.model.setFilter(.people)
        await window.run { window.list.scope == .directMessages && window.shownRooms.count == 10 && window.scheduler.state == .paused }
        #expect(window.shownRooms == Array(rooms.reversed()))
        return window
    }

    enum ReplySituation: Sendable, CaseIterable { case visible, incoming, browsing }

    /// A visible DM stays in view when our reply takes it to the top. An incoming message,
    /// or deliberately browsing away before a send completes, must leave our place alone.
    @Test(arguments: ReplySituation.allCases)
    func replyingFromLowerInTheInbox(_ situation: ReplySituation) async throws {
        let store = try await ListsStore.make()
        let window = try await Self.datedConversations(in: store)
        window.window.setContentSize(NSSize(width: 390, height: 425))
        window.window.contentView?.layoutSubtreeIfNeeded()
        let list = window.list
        let active = Self.rooms[0]
        list.select(active)
        let table = list.table
        let before = try #require(list.row(of: active))

        if situation == .browsing { table.scrollRowToVisible(2) }
        let visible = table.visibleRect

        #expect(visible.minY > 0)
        #expect(visible.contains(table.rect(ofRow: before)) == (situation != .browsing))
        let sender = situation == .incoming ? ListsStore.alice : ListsStore.me
        try await store.sync([ListsMessage("$reply", in: active, from: sender, body: "See you there", at: 1_700_001_100_000)])
        await window.run { window.shownRooms.first == active && window.scheduler.state == .paused }
        let selected = try #require(list.row(of: active))
        #expect(table.visibleRect.contains(table.rect(ofRow: selected)) == (situation == .visible))
        #expect(table.selectedRow == selected)
        window.close()
        await store.release()
    }

    /// Fresh previews still arrive, but do not move targets while someone is choosing a matching DM.
    @Test func findingADirectMessageKeepsTargetsStableWhileTheInboxReorders() async throws {
        let store = try await ListsStore.make()
        let window = try await Self.datedConversations(in: store)
        let field = window.list.findField
        _ = window.window.makeFirstResponder(field)
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText("Room", replacementRange: NSRange(location: NSNotFound, length: 0))
        let original = window.list.rows.compactMap(\.item).map(\.id)
        #expect(original == window.shownRooms)
        editor.doCommand(by: #selector(NSResponder.moveUp(_:)))
        #expect(window.list.directMatch == original[9])
        editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
        editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
        #expect(window.list.directMatch == original[1])

        try await store.sync([Self.message("$bump", in: Self.rooms[0], at: 1_000)])
        await window.run { window.shownRooms.first == Self.rooms[0] && window.scheduler.state == .paused }
        #expect(window.list.rows.compactMap(\.item).map(\.id) == original)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(window.opened.map(\.room) == [Self.rooms[8]])
        #expect(window.list.directMatch == nil && window.list.rows.first?.item?.id == Self.rooms[0])
        window.close()
        await store.release()
    }

    /// A mouse user selects a room and keeps the pointer over the list: the list never takes keyboard focus, a
    /// reorder waits at most 2 s for the pointer and then applies, and the selection follows the selected room to
    /// its new row (R2-PERFORMANCE-14).
    @Test func mouseSelectedRoomKeepsListUnfrozenAndReorders() async throws {
        let store = try await ListsStore.make()
        let window = try await Self.datedConversations(in: store)
        let selected = window.shownRooms[3]
        window.list.pointerMoved(.inside)
        window.list.table.selectRowIndexes(IndexSet(integer: try #require(window.list.row(of: selected))), byExtendingSelection: false)

        try await store.sync([Self.message("$bump", in: Self.rooms[0], at: 1_000)])
        await window.run { window.modelRooms.first == Self.rooms[0] && window.scheduler.state == .paused }
        let heldOrder = window.shownRooms
        await window.time.advance(by: .seconds(2))
        await window.run { window.shownRooms == window.modelRooms && window.scheduler.state == .paused }
        let appliedOrder = window.shownRooms
        let selectedRow = window.list.table.selectedRow

        #expect(window.opened == [OpenedRoom(room: selected, origin: .pointer)])
        #expect(window.window.firstResponder !== window.list.table)
        #expect(heldOrder.first == Self.rooms[9])
        #expect(appliedOrder.first == Self.rooms[0])
        #expect(appliedOrder == window.modelRooms)
        #expect(window.list.room(atRow: selectedRow) == selected)
        #expect(window.list.statistics.updateAnnouncements == 0)
        window.close()
        await store.release()
    }

    @Test func reachingForAnotherConversationRenewsTheHoldButAStationaryPointerDoesNot() async throws {
        let store = try await ListsStore.make()
        let window = try await Self.datedConversations(in: store)
        let list = window.list
        let order = window.shownRooms
        let table = list.table
        var point = table.convert(NSPoint(x: 60, y: table.rect(ofRow: 1).midY), to: nil)
        list.hover.pointerSource = { point }
        list.hover.recompute(.move)
        try await store.sync([Self.message("$arrived", in: Self.rooms[0], at: 1_000)])
        await window.run { window.modelRooms.first == Self.rooms[0] && window.scheduler.state == .paused }
        await window.time.advance(by: .milliseconds(1_900))
        point = table.convert(NSPoint(x: 80, y: table.rect(ofRow: 2).midY), to: nil)
        list.hover.recompute(.move)
        await window.time.advance(by: .milliseconds(200))
        await window.run { window.scheduler.state == .paused }
        #expect(window.shownRooms == order)
        list.hover.recompute()
        await window.time.advance(by: .seconds(2))
        await window.run { window.shownRooms == window.modelRooms }
        #expect(window.shownRooms.first == Self.rooms[0])
        window.close()
        await store.release()
    }

    /// The list can appear under a stationary pointer without first receiving mouseEntered.
    /// A visible menu button still belongs to its row until the pointer leaves or the hold expires.
    @Test func aHoveredRowHoldsItsPlaceWithoutAnEntryEvent() async throws {
        let store = try await ListsStore.make()
        let window = try await Self.datedConversations(in: store)
        let list = window.list
        let initial = window.shownRooms
        let index = try #require(list.row(of: initial[1]))
        let row = try #require(list.table.rowView(atRow: index, makeIfNecessary: true))
        let point = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
        list.hover.pointerSource = { point }
        list.hover.recompute(.move)
        #expect(list.hover.current != nil)
        try await store.sync([Self.message("$bump", in: Self.rooms[0], at: 1_000)])
        await window.run { window.modelRooms.first == Self.rooms[0] && window.scheduler.state == .paused }
        #expect(window.shownRooms == initial)
        #expect(list.shownRooms == initial)
        list.hover.pointerSource = { nil }
        list.hover.recompute(.move)
        await window.run { window.scheduler.state == .paused }
        #expect(window.shownRooms == window.modelRooms)
        #expect(list.shownRooms == window.modelRooms)
        window.close()
        await store.release()
    }

    /// With the pointer outside and no focus in the list, a reorder applies at the next frame.
    @Test func reorderWithoutPointerOrFocusAppliesAtTheNextFrame() async throws {
        let store = try await ListsStore.make()
        let window = try await Self.datedConversations(in: store)
        let applications = window.list.statistics.applications

        try await store.sync([Self.message("$bump", in: Self.rooms[2], at: 1_000)])
        await window.run { window.modelRooms.first == Self.rooms[2] && window.scheduler.state == .paused }

        #expect(window.shownRooms == window.modelRooms)
        #expect(window.list.statistics.applications == applications + 1)
        window.close()
        await store.release()
    }

    /// While the list holds keyboard focus a reorder is frozen: the focused room keeps its row, a new message's
    /// badge applies in place, and the moves apply with one "Room list updated" announcement once focus leaves
    /// (attack R1-P16).
    @Test func keyboardFocusedListFreezesMovesUntilFocusLeaves() async throws {
        let store = try await ListsStore.make()
        let window = try await Self.datedConversations(in: store)
        _ = window.window.makeFirstResponder(window.list.table)
        let focusedRoom = window.shownRooms[4]
        window.list.table.selectRowIndexes(IndexSet(integer: try #require(window.list.row(of: focusedRoom))), byExtendingSelection: false)
        let before = window.shownRooms

        try await store.sync([Self.message("$bump", in: Self.rooms[0], at: 1_000)])
        await window.run { window.modelRooms.first == Self.rooms[0] && window.scheduler.state == .paused }
        let frozen = window.shownRooms
        let frozenBadge = window.list.displayed.first { $0.id == Self.rooms[0] }?.badge
        _ = window.window.makeFirstResponder(nil)
        await window.run { window.shownRooms == window.modelRooms && window.scheduler.state == .paused }

        #expect(frozen == before)
        #expect(window.shownRooms[4] != focusedRoom || before == window.modelRooms)
        #expect(frozen[4] == focusedRoom)
        #expect(frozenBadge == window.model.content.items.first { $0.id == Self.rooms[0] }?.badge)
        #expect(window.shownRooms.first == Self.rooms[0])
        #expect(window.poster.announcements == ["Room list updated"])
        window.close()
        await store.release()
    }
}
