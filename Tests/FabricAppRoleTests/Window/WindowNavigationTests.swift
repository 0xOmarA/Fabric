import FabricAppRole
import FabricCore
@testable import FabricPresentation
import FabricStore
import FabricUI
import Testing

/// Go › Next and Previous Room, Next Unread, Back and Forward as pure rules (ES 1.8.8): `RoomTraversal` steps through the
/// room list's rows as drawn, past the section headers, from no row at the top or the bottom, without wrapping; `NavigationHistory` retraces the rooms
/// the window showed, drops the rooms ahead on a new visit after going back, and keeps the newest `limit` entries. The
/// window's commands applying them are `WindowCommandsTests`'.
struct WindowNavigationTests {
    /// Next from no room lands on the first row and walks down to the last, where no further Next exists; Previous from
    /// no room starts at the bottom, and from the last row returns to the one above it.
    @Test func nextAndPreviousFollowTheDrawnListFromNoRoomAndStopAtTheEnds() throws {
        // Arrange
        let rows = try Self.rows([.none, .none, .none])
        let rooms = rows.compactMap { $0.item?.id }

        // Act
        let first = RoomTraversal.target(from: nil, in: rows, step: .next, rooms: .any)
        let second = RoomTraversal.target(from: .room(rooms[0], .rooms), in: rows, step: .next, rooms: .any)
        let beyondLast = RoomTraversal.target(from: .room(rooms[2], .rooms), in: rows, step: .next, rooms: .any)
        let fromBottom = RoomTraversal.target(from: nil, in: rows, step: .previous, rooms: .any)
        let aboveLast = RoomTraversal.target(from: .room(rooms[2], .rooms), in: rows, step: .previous, rooms: .any)
        let aboveFirst = RoomTraversal.target(from: .room(rooms[0], .rooms), in: rows, step: .previous, rooms: .any)

        // Assert
        #expect(first == .room(rooms[0], .rooms))
        #expect(second == .room(rooms[1], .rooms))
        #expect(beyondLast == TraversalTarget.none)
        #expect(fromBottom == .room(rooms[2], .rooms))
        #expect(aboveLast == .room(rooms[1], .rooms))
        #expect(aboveFirst == TraversalTarget.none)
    }

    /// Next Unread skips the rooms whose badge claims nothing (no unread, or not counted yet) and lands on each room that
    /// claims something unread, the user's own "marked unread" included; past the last such room it finds none.
    @Test func nextUnreadSkipsRoomsWhoseBadgeClaimsNothingAndStopsAfterTheLastUnread() throws {
        // Arrange
        let rows = try Self.rows([.none, .notCounted, .quiet, .none, .markedUnread, .none])
        let rooms = rows.compactMap { $0.item?.id }

        // Act
        let first = RoomTraversal.target(from: nil, in: rows, step: .next, rooms: .unread)
        let second = RoomTraversal.target(from: .room(rooms[2], .rooms), in: rows, step: .next, rooms: .unread)
        let beyond = RoomTraversal.target(from: .room(rooms[4], .rooms), in: rows, step: .next, rooms: .unread)
        let backwards = RoomTraversal.target(from: .room(rooms[4], .rooms), in: rows, step: .previous, rooms: .unread)

        // Assert
        #expect(first == .room(rooms[2], .rooms))
        #expect(second == .room(rooms[4], .rooms))
        #expect(beyond == TraversalTarget.none)
        #expect(backwards == .room(rooms[2], .rooms))
    }

    /// A shown room the list no longer draws (another filter, a room left) counts as no room: Next starts at the top.
    @Test func aShownRoomTheListNoLongerDrawsCountsAsNoRoom() throws {
        // Arrange
        let rows = try Self.rows([.none, .none])
        let elsewhere = try RoomId("!elsewhere:fabric.test")

        // Act
        let next = RoomTraversal.target(from: .room(elsewhere, .rooms), in: rows, step: .next, rooms: .any)

        // Assert
        #expect(next == .room(try #require(rows[1].item).id, .rooms))
    }

    /// Back and Forward retrace the rooms visited and stop at the ends; a visit after going back drops the rooms ahead,
    /// as a browser does, so Forward is then gone.
    @Test func backAndForwardRetraceVisitsAndAVisitAfterGoingBackDropsTheRoomsAhead() throws {
        // Arrange
        let entries = try (0..<4).map { try Self.entry($0) }
        var history = NavigationHistory()
        for entry in entries.prefix(3) {
            history.visit(entry)
        }

        // Act
        let forwardAtEnd = history.canStep(.forward)
        let back = history.step(.back)
        let backAgain = history.step(.back)
        let beyondFirst = history.step(.back)
        let forward = history.step(.forward)
        history.visit(entries[3])
        let forwardAfterVisit = history.canStep(.forward)
        let back3 = history.step(.back)

        // Assert
        #expect(forwardAtEnd == false)
        #expect(back == .moved(entries[1]))
        #expect(backAgain == .moved(entries[0]))
        #expect(beyondFirst == .atEnd)
        #expect(forward == .moved(entries[1]))
        #expect(forwardAfterVisit == false)
        #expect(history.entries == [entries[0], entries[1], entries[3]])
        #expect(back3 == .moved(entries[1]))
    }

    /// Visiting the room already current adds no entry (Back and Forward, which show the room they reach, never grow the
    /// history), and a long session keeps exactly the newest `NavigationHistory.limit` rooms.
    @Test func revisitingTheCurrentRoomAddsNothingAndTheHistoryKeepsTheNewestLimit() throws {
        // Arrange
        let count = NavigationHistory.limit + 5
        let entries = try (0..<count).map { try Self.entry($0) }
        var repeated = NavigationHistory()
        var long = NavigationHistory()

        // Act
        repeated.visit(entries[0])
        repeated.visit(entries[0])
        for entry in entries {
            long.visit(entry)
        }

        // Assert
        #expect(repeated.entries == [entries[0]])
        #expect(long.entries == Array(entries.suffix(NavigationHistory.limit)))
        #expect(long.current == entries.last)
    }

    /// The History card's conversations are the ones the window showed, the one shown last first, each once: a step
    /// back puts the room it reaches first, as a new visit does, and a room visited again moves up rather than repeating.
    @Test func recentConversationsAreTheShownOnesLastFirstEachOnce() throws {
        // Arrange
        let entries = try (0..<3).map { try Self.entry($0) }
        var history = NavigationHistory()
        for entry in entries {
            history.visit(entry)
        }

        // Act
        let visited = history.recent
        _ = history.step(.back)
        let afterBack = history.recent
        history.visit(entries[0])
        let afterRevisit = history.recent

        // Assert
        #expect(visited == [entries[2].room, entries[1].room, entries[0].room])
        #expect(afterBack == [entries[1].room, entries[2].room, entries[0].room])
        #expect(afterRevisit == [entries[0].room, entries[1].room, entries[2].room])
    }

    /// The Rooms header, then one drawn row per badge: rooms `!room0`, `!room1`, … in order.
    static func rows(_ badges: [RoomBadge]) throws -> [SidebarRow] {
        [.header(SidebarHeader(section: .rooms, collapsed: false, first: true, count: badges.count))]
            + (try badges.enumerated().map { index, badge in
                .room(
                    RoomListItem(
                        id: try RoomId("!room\(index):fabric.test"), section: .rooms, title: .plain(UserText("Room \(index)")), avatar: .none,
                        preview: .none, badge: badge, directness: .notDirect, encryption: .unknown, sendQueue: .empty, health: .healthy),
                    in: .rooms)
            })
    }

    /// The history entry of room `index` of one account.
    static func entry(_ index: Int) throws -> HistoryEntry {
        HistoryEntry(account: try AccountKey("0123456789abcdef0123456789abcdef"), room: try RoomId("!room\(index):fabric.test"))
    }
}
