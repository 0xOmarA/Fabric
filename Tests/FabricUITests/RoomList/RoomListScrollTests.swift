import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Testing

/// The room list grows by a page when the user scrolls near its end (ES 1.8.4): the clip view's scrolling reaches the
/// controller through its notification observation during the scroll itself (backbone 3.7, CR-W13-41).
@MainActor
@Suite(.scratchDirectory)
struct RoomListScrollTests {
    /// One page and ten rooms more than fit in it.
    static let rooms = (0..<(RoomListModel.pageRows + 10)).map { try! RoomId("!scroll\($0):example.org") }

    @Test func insertingAChannelBelowAPartlyClippedHeaderKeepsTheVisibleChannelsStill() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let rooms = Array(Self.rooms.prefix(46))
        try await store.joinAll(rooms.enumerated().map { ListsRoom(room: $1, name: "Room \($0)", members: [ListsStore.alice]) })
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == rooms.count && window.scheduler.state == .paused }
        let clip = try #require(list.table.enclosingScrollView?.contentView)
        let row = try #require(list.row(of: rooms[0]))
        let frame = list.table.rect(ofRow: row)
        clip.scroll(to: NSPoint(x: 0, y: frame.minY - 14))
        let offset = frame.minY - clip.bounds.minY

        let joined = try RoomId("!new:example.org")

        // Act
        try await store.join(joined, name: "Announcements", members: [ListsStore.alice])
        await window.run { list.row(of: joined) != nil && window.scheduler.state == .paused }
        let moved = try #require(list.row(of: rooms[0]))
        let newOffset = list.table.rect(ofRow: moved).minY - clip.bounds.minY
        window.close()
        await store.release()

        // Assert
        #expect(moved == row + 1)
        #expect(newOffset == offset)
    }

    @Test func homeAndDMsKeepSeparateScrollPositionsWhenTheSameConversationIsRestored() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let rooms = Array(Self.rooms.prefix(48))
        try await store.joinAll(rooms.enumerated().map { ListsRoom(room: $1, name: "Room \($0)", members: [ListsStore.alice]) })
        try await store.sync(rooms.enumerated().map { ListsMessage("$m\($0)", in: $1, body: "hello", at: 1_700_000_100_000 + Int64($0) * 1_000) })
        let direct = rooms.suffix(20).map { "\"\($0.rawValue)\"" }.joined(separator: ",")
        try await store.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:example.org":[\#(direct)]}"#)
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == rooms.count && window.scheduler.state == .paused }
        let clip = try #require(list.table.enclosingScrollView?.contentView)
        list.select(rooms[0])
        clip.scroll(to: NSPoint(x: 0, y: 499))
        let home = clip.bounds.minY

        // Act
        window.model.setFilter(.people)
        await window.run { list.scope == .directMessages && window.scheduler.state == .paused }
        let newList = clip.bounds.minY
        list.select(rooms[47])
        clip.scroll(to: NSPoint(x: 0, y: 227))
        let dms = clip.bounds.minY
        window.model.setFilter(.all)
        await window.run { list.scope == .account && window.scheduler.state == .paused }
        list.select(rooms[0])
        let homeAgain = clip.bounds.minY
        window.model.setFilter(.people)
        await window.run { list.scope == .directMessages && window.scheduler.state == .paused }
        list.select(rooms[47])
        let dmsAgain = clip.bounds.minY
        list.select(rooms[46])
        let explicitChoice = clip.bounds.minY
        window.close()
        await store.release()

        // Assert
        #expect(home > dms && dms > 0)
        #expect(newList == 0)
        #expect(homeAgain == home)
        #expect(dmsAgain == dms)
        #expect(explicitChoice < dms)
    }

    /// Scrolling to the end of the first page asks for the next one within the scroll, and the list then shows every
    /// room.
    @Test(arguments: [RoomListFilter.all, .space(try! RoomId("!space:example.org"))])
    func scrollingToTheEndAppendsRoomsInTheDisplayedOrder(scope: RoomListFilter) async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.joinAll(Self.rooms.enumerated().map { ListsRoom(room: $1, name: "Room \($0)", members: [ListsStore.alice]) })
        if case .space(let space) = scope {
            try await store.joinAll([ListsRoom(room: space, name: "Paging space", kind: .space, children: Self.rooms)])
        }
        try await store.sync(Self.rooms.enumerated().map { ListsMessage("$m\($0)", in: $1, body: "hello", at: 1_700_000_100_000 + Int64($0) * 1_000) })
        let window = RoomListWindow(store: store)
        if case .space = scope {
            window.model.setUnreadRows(true)
        }
        window.model.setFilter(scope)
        await window.run { window.shownRooms.count == RoomListModel.pageRows && window.scheduler.state == .paused }
        let firstPage = window.list.rows.compactMap { $0.item?.id }

        // Act
        window.list.table.scrollRowToVisible(window.list.rows.count - 1)
        let requestedNextPage = window.frames.running
        if requestedNextPage {
            await window.run { window.shownRooms.count == Self.rooms.count && window.scheduler.state == .paused }
        }
        let shown = window.list.rows.compactMap { $0.item?.id }
        window.close()
        await store.release()

        // Assert
        #expect(firstPage == Array(Self.rooms.prefix(RoomListModel.pageRows)))
        #expect(requestedNextPage)
        #expect(shown == Self.rooms)
    }
}
