import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Testing

/// Focus that survives live updates (ES 1.8.4, 1.8.5, 1.8.9; C102, attack R1-P16).
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(2)))
struct FocusSurvivalTests {
    /// The timeline's room.
    static let room = try! RoomId("!focus:example.org")

    /// A message from Alice numbered `index`.
    static func message(_ index: Int) -> ListsMessage {
        ListsMessage("$f\(index)", in: room, body: "focus message \(index)", at: 1_700_000_100_000 + Int64(index) * 1_000)
    }

    /// Where the focused row stands after an update.
    struct FocusState: Equatable {
        /// Whether the row of the focused item reports accessibility focus.
        let focused: Bool
        /// Its offset from the viewport's top.
        let offset: CGFloat
        /// Whether its view was replaced without a focus re-post for the new view.
        let replacedWithoutRepost: Bool
    }

    /// The focus state of `row` in `window`, compared with its view before the update.
    static func state(of row: TimelineRowID, in window: TimelineWindow, before view: NSTableRowView?) -> FocusState {
        let table = window.timeline.table
        let clip = window.timeline.view.subviews.compactMap { $0 as? NSScrollView }.first?.contentView
        guard let index = window.timeline.displayed.firstIndex(where: { $0.id == row }), let clip else {
            return FocusState(focused: false, offset: .nan, replacedWithoutRepost: true)
        }
        let current = table.rowView(atRow: index, makeIfNecessary: false)
        let reposted = window.poster.posts.contains { $0.notification == .focusedUIElementChanged && ($0.element as? NSTableRowView) === current }
        return FocusState(
            focused: current?.isAccessibilityFocused() ?? false, offset: (table.rect(ofRow: index).minY - clip.documentVisibleRect.minY).rounded(),
            replacedWithoutRepost: current !== view && !reposted)
    }

    /// A VoiceOver user focuses a row in the middle of a timeline; thirty new messages shift the window at the live
    /// end and then a hundred older rows are prepended: after each update the same item's row holds accessibility
    /// focus at the same offset from the viewport's top, and any replaced view got focus re-posted. In the room list,
    /// a keyboard-focused row keeps its place while a reorder is frozen, and after the user's "Update list" the
    /// selection follows the room to its new row.
    @Test func focusedRowSurvivesReorderAndWindowShift() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Focus", members: [ListsStore.alice])
        try await store.sync((0..<200).map(Self.message))
        let window = TimelineWindow(store: store)
        let model = await window.show(Self.room)
        let table = window.timeline.table
        let clip = try #require(window.timeline.view.subviews.compactMap { $0 as? NSScrollView }.first).contentView
        clip.scroll(to: NSPoint(x: 0, y: table.bounds.height / 2))
        window.layout()
        let visible = table.rows(in: clip.documentVisibleRect)
        let focusedIndex = visible.lowerBound + 2
        let focusedRow = window.timeline.displayed[focusedIndex].id
        let focusedView = table.rowView(atRow: focusedIndex, makeIfNecessary: false)
        focusedView?.setAccessibilityFocused(true)
        let offset = (table.rect(ofRow: focusedIndex).minY - clip.documentVisibleRect.minY).rounded()
        let rooms = try await RoomListReorderFixture.make(in: store)

        // Act
        try await store.sync((200..<230).map(Self.message))
        await window.run { window.timeline.displayed.contains { $0.id == .item(.event(try! EventId("$f229"))) } && window.scheduler.state == .paused }
        let afterShift = Self.state(of: focusedRow, in: window, before: focusedView)
        let shiftedView = window.timeline.displayed.firstIndex { $0.id == focusedRow }.flatMap { table.rowView(atRow: $0, makeIfNecessary: false) }
        let rowsBeforeGrowth = window.timeline.displayed.count
        model.loadOlder()
        await window.run { window.timeline.displayed.count > rowsBeforeGrowth && window.scheduler.state == .paused }
        let afterGrowth = Self.state(of: focusedRow, in: window, before: shiftedView)
        let listOutcome = await rooms.reorderWhileFocused()

        // Assert
        #expect(afterShift == FocusState(focused: true, offset: offset, replacedWithoutRepost: false))
        #expect(afterGrowth == FocusState(focused: true, offset: offset, replacedWithoutRepost: false))
        #expect(window.timeline.displayed.count > rowsBeforeGrowth)
        #expect(listOutcome.frozenRow == listOutcome.focusedRowBefore)
        #expect(listOutcome.selectedRoomAfterUpdate == listOutcome.focusedRoom)
        #expect(listOutcome.orderAfterUpdate == listOutcome.modelOrder)
        #expect(listOutcome.keyboardFocusKept)
        rooms.close()
        window.close()
        await store.release()
    }
}

/// The room-list half of the focus test: ten rooms in their own window over the same store.
@MainActor
struct RoomListReorderFixture {
    /// The window.
    let window: RoomListWindow
    /// The rooms.
    let rooms: [RoomId]

    /// Ten joined rooms with their last messages in order, shown in a room-list window.
    static func make(in store: ListsStore) async throws -> RoomListReorderFixture {
        let rooms = (0..<10).map { try! RoomId("!focuslist\($0):example.org") }
        try await store.joinAll(rooms.enumerated().map { ListsRoom(room: $1, name: "List \($0)") })
        try await store.sync(rooms.enumerated().map { ListsMessage("$l\($0)", in: $1, body: "list \($0)", at: 1_700_000_200_000 + Int64($0) * 1_000) })
        let window = RoomListWindow(store: store)
        await window.run { window.shownRooms.count >= 10 && window.scheduler.state == .paused }
        return RoomListReorderFixture(window: window, rooms: rooms)
    }

    /// Focuses the list on row 4 by keyboard, bumps the oldest room, then asks for the new order.
    func reorderWhileFocused() async -> ListReorderOutcome {
        _ = window.window.makeFirstResponder(window.list.table)
        window.list.table.selectRowIndexes(IndexSet(integer: 4), byExtendingSelection: false)
        let focusedRoom = window.shownRooms[4]
        _ = try? await window.store.sync([ListsMessage("$lbump", in: rooms[0], body: "bump", at: 1_700_000_900_000)])
        await window.run { window.modelRooms.first == rooms[0] && window.scheduler.state == .paused }
        let frozenRow = window.shownRooms.firstIndex(of: focusedRoom)
        window.list.refreshOrder()
        await window.run { window.shownRooms == window.modelRooms && window.scheduler.state == .paused }
        let selected = window.list.displayed.indices.contains(window.list.table.selectedRow) ? window.list.displayed[window.list.table.selectedRow].id : nil
        return ListReorderOutcome(
            focusedRoom: focusedRoom, focusedRowBefore: 4, frozenRow: frozenRow, selectedRoomAfterUpdate: selected, orderAfterUpdate: window.shownRooms,
            modelOrder: window.modelRooms, keyboardFocusKept: window.window.firstResponder === window.list.table)
    }

    /// Closes the window.
    func close() {
        window.close()
    }
}

/// What the room-list half observed.
struct ListReorderOutcome {
    /// The room focused before the reorder.
    let focusedRoom: RoomId
    /// Its row before.
    let focusedRowBefore: Int
    /// Its row while the reorder was frozen.
    let frozenRow: Int?
    /// The selected room after "Update list".
    let selectedRoomAfterUpdate: RoomId?
    /// The order after "Update list".
    let orderAfterUpdate: [RoomId]
    /// The model's order.
    let modelOrder: [RoomId]
    /// Whether the list kept keyboard focus.
    let keyboardFocusKept: Bool
}
