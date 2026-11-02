import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Testing

/// Focus that survives live updates (ES 1.8.4, 1.8.5, 1.8.9; C102, attack R1-P16).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct FocusSurvivalTests {
    /// The timeline's room.
    static let room = try! RoomId("!focus:example.org")

    /// A message from Alice numbered `index`.
    static func message(_ index: Int) -> ListsMessage {
        ListsMessage("$f\(index)", in: room, body: "focus message \(index)", at: 1_700_000_100_000 + Int64(index) * 1_000)
    }

    /// The redaction of the message numbered `index` (room version 11 carries `redacts` in the content).
    static func redaction(of index: Int) -> ListsMessage {
        ListsMessage(
            "$redact\(index)", in: room, from: ListsStore.alice, type: "m.room.redaction", content: #"{"redacts":"$f\#(index)"}"#,
            at: 1_700_000_900_000 + Int64(index))
    }

    /// Where the focused row stands after an update.
    struct FocusState: Equatable {
        /// Whether the row of the focused item reports accessibility focus.
        let focused: Bool
        /// Its offset from the viewport's top.
        let offset: CGFloat
        /// Whether the update replaced its row view.
        let viewReplaced: Bool
        /// The `focusedUIElementChanged` posts for its current view made by the update.
        let reposts: Int
    }

    /// What one update did to the focused row and to the window.
    struct UpdateOutcome {
        /// The focused row after the update.
        let state: FocusState
        /// Its row view after the update.
        let view: NSTableRowView?
        /// The first row of the window after the update.
        let firstRow: TimelineRowID?
    }

    /// Runs `update`, then frames until `done` holds, and reports the focused `row` against its view `before`.
    static func outcome(
        of row: TimelineRowID, in window: TimelineWindow, before view: NSTableRowView?, update: () async throws -> Void, until done: () -> Bool
    ) async throws -> UpdateOutcome {
        let postsBefore = window.poster.posts.count
        try await update()
        await window.run { done() && window.scheduler.state == .paused }
        let table = window.timeline.table
        let clip = window.timeline.view.subviews.compactMap { $0 as? NSScrollView }.first?.contentView
        guard let index = window.timeline.displayed.firstIndex(where: { $0.id == row }), let clip else {
            return UpdateOutcome(state: FocusState(focused: false, offset: .nan, viewReplaced: true, reposts: 0), view: nil, firstRow: nil)
        }
        let current = table.rowView(atRow: index, makeIfNecessary: false)
        let reposts = window.poster.posts[postsBefore...].filter {
            $0.notification == .focusedUIElementChanged && ($0.element as? NSTableRowView) === current
        }.count
        let state = FocusState(
            focused: current?.isAccessibilityFocused() ?? false, offset: (table.rect(ofRow: index).minY - clip.documentVisibleRect.minY).rounded(),
            viewReplaced: current !== view, reposts: reposts)
        return UpdateOutcome(state: state, view: current, firstRow: window.timeline.displayed.first?.id)
    }

    /// Whether `row` of `window` is drawn as a redacted message.
    static func isRedacted(_ row: TimelineRowID, in window: TimelineWindow) -> Bool {
        window.timeline.displayed.contains { item in
            guard item.id == row, case .redacted = item.content else {
                return false
            }
            return true
        }
    }

    /// A VoiceOver user focuses a row in the middle of a full 400-row window at the live end. Thirty new messages shift
    /// the window (its oldest rows leave), the focused message is redacted (its row becomes another kind of row, so its
    /// view is replaced), and then older rows are paged in at the top: after each update the same item's row holds
    /// accessibility focus at the same offset from the viewport's top, and only the replaced view got focus re-posted,
    /// once. The window grows to its 400 rows as a fast scroll to the top grows it: three requests for older rows before
    /// the first read lands, which the query answers with one read of the last.
    @Test func focusedRowSurvivesReorderAndWindowShift() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Focus", members: [ListsStore.alice])
        try await store.sync((0..<500).map(Self.message))
        let window = TimelineWindow(store: store)
        let model = await window.show(Self.room)
        let pageRows = window.timeline.displayed.count
        for _ in 0..<3 {
            model.loadOlder()
        }
        try #require(model.windowRows == .maximum, "three requests grew the window from one page to the maximum")
        await window.run { window.timeline.displayed.count > pageRows && window.scheduler.state == .paused }
        let table = window.timeline.table
        let clip = try #require(window.timeline.view.subviews.compactMap { $0 as? NSScrollView }.first).contentView
        clip.scroll(to: NSPoint(x: 0, y: table.bounds.height / 2))
        window.layout()
        let visible = table.rows(in: clip.documentVisibleRect)
        let focusedIndex = visible.lowerBound + 2
        let focusedRow = window.timeline.displayed[focusedIndex].id
        guard case .item(.event(let focusedEvent)) = focusedRow, let focusedNumber = Int(focusedEvent.rawValue.dropFirst(2)) else {
            Issue.record("the focused row is not a message")
            return
        }
        let focusedView = table.rowView(atRow: focusedIndex, makeIfNecessary: false)
        focusedView?.setAccessibilityFocused(true)
        let offset = (table.rect(ofRow: focusedIndex).minY - clip.documentVisibleRect.minY).rounded()
        let firstRowBefore = window.timeline.displayed.first?.id

        // Act
        let shift = try await Self.outcome(of: focusedRow, in: window, before: focusedView) {
            try await store.sync((500..<530).map(Self.message))
        } until: {
            window.timeline.displayed.contains { $0.id == .item(.event(try! EventId("$f529"))) }
        }
        let redaction = try await Self.outcome(of: focusedRow, in: window, before: shift.view) {
            try await store.sync([Self.redaction(of: focusedNumber)])
        } until: {
            Self.isRedacted(focusedRow, in: window)
        }
        let paging = try await Self.outcome(of: focusedRow, in: window, before: redaction.view) {
            model.loadOlder()
        } until: {
            window.timeline.displayed.first?.id != redaction.firstRow
        }

        // Assert
        #expect(shift.state == FocusState(focused: true, offset: offset, viewReplaced: false, reposts: 0))
        #expect(shift.firstRow != firstRowBefore)
        #expect(redaction.state == FocusState(focused: true, offset: offset, viewReplaced: true, reposts: 1))
        #expect(Self.isRedacted(focusedRow, in: window))
        #expect(paging.state == FocusState(focused: true, offset: offset, viewReplaced: false, reposts: 0))
        #expect(paging.firstRow != redaction.firstRow)
        #expect(window.timeline.statistics.focusReposts == 1)
        window.close()
        await store.release()
    }

    /// In the room list, a keyboard-focused row keeps its place while a reorder is frozen, and after the user's "Update
    /// list" the selection follows the room to its new row and the list keeps keyboard focus.
    @Test func keyboardFocusedRoomRowHoldsItsPlaceUntilTheListIsUpdated() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let rooms = try await RoomListReorderFixture.make(in: store)

        // Act
        let listOutcome = await rooms.reorderWhileFocused()

        // Assert
        #expect(listOutcome.frozenRow == listOutcome.focusedRowBefore)
        #expect(listOutcome.selectedRoomAfterUpdate == listOutcome.focusedRoom)
        #expect(listOutcome.orderAfterUpdate == listOutcome.modelOrder)
        #expect(listOutcome.keyboardFocusKept)
        rooms.close()
        await store.release()
    }
}

/// The room-list focus test's fixture: ten rooms in their own window over a lists store.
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
