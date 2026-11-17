import AppKit
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricUI
import Testing

/// Dragging a row between the sidebar's sections (DESIGN.md 3.4.7): which rows lift, which sections take them, and the
/// orders a drop into an ordered section writes; and the swipe actions' words, symbols and edges (3.4.5).
@MainActor
@Suite
struct SidebarDropRulesTests {
    /// A joined room's row lifts; an invitation's, a knocked row, a held row and every row of a guest do not.
    @Test func onlyJoinedRowsOfAFullAccountLift() throws {
        // Arrange
        let joined = SidebarRow.room(try SidebarListTests.item("Plans"), in: .rooms)
        let invited = SidebarRow.room(try SidebarListTests.item("Invite", section: .invites), in: .invitations)
        let knocked = SidebarRow.room(try SidebarListTests.item("Knock", standing: .knocked), in: .invitations)
        let held = SidebarRow.room(try SidebarListTests.item("Held", standing: .held(.banned)), in: .rooms)
        let header = SidebarRow.header(SidebarHeader(section: .rooms, collapsed: false, first: true, count: 1))

        // Act
        let lifts = [joined, invited, knocked, held, header].map { SidebarDropRules.draggable($0, mayMove: true) }
        let guestLifts = SidebarDropRules.draggable(joined, mayMove: false)

        // Assert
        #expect(lifts == [true, false, false, false, false])
        #expect(!guestLifts)
    }

    /// Favourites, a user tag and Low Priority take any joined room; Rooms takes a room and Direct Messages a direct
    /// conversation, each only from a tag section; Invitations and a subspace take nothing; a guest drops nowhere.
    @Test func sectionsRefuseDropsTheyCannotTake() throws {
        // Arrange
        let subspace = SidebarSectionID.subspace(SidebarSubspace(position: 0, space: try RoomId("!sub:example.org"), name: "Sub"))
        let cases: [(SidebarSectionID, SidebarSectionID, Directness, Bool)] = [
            (.favourites, .rooms, .notDirect, true),
            (.userTag("work"), .directMessages, .direct, true),
            (.lowPriority, .favourites, .notDirect, true),
            (.favourites, .favourites, .notDirect, true),
            (.rooms, .favourites, .notDirect, true),
            (.rooms, .userTag("work"), .notDirect, true),
            (.directMessages, .lowPriority, .direct, true),
            (.rooms, .rooms, .notDirect, false),
            (.rooms, .favourites, .direct, false),
            (.directMessages, .favourites, .notDirect, false),
            (.directMessages, .rooms, .direct, false),
            (.invitations, .favourites, .notDirect, false),
            (subspace, .favourites, .notDirect, false),
            (.favourites, .invitations, .notDirect, false),
        ]

        // Act
        let answers = cases.map { SidebarDropRules.accepts($0.0, from: $0.1, directness: $0.2, mayMove: true) }
        let guest = SidebarDropRules.accepts(.favourites, from: .rooms, directness: .notDirect, mayMove: false)

        // Assert
        #expect(answers == cases.map(\.3))
        #expect(!guest)
    }

    /// A drop between ordered neighbours writes the moved room's order midway; at the end, after the last ordered
    /// room; before a room without an order, after the last ordered one; within the section, the moved room's own old
    /// order is not a neighbour.
    @Test func dragIntoAnOrderedSectionWritesOrderBetweenNeighbours() throws {
        // Arrange
        let (a, b, c, d) = (try RoomId("!a:x.org"), try RoomId("!b:x.org"), try RoomId("!c:x.org"), try RoomId("!d:x.org"))
        let stored: [(room: RoomId, order: Double?)] = [(a, 0.25), (b, 0.75), (c, nil)]

        // Act
        let between = SidebarDropOrder.writes(moving: d, to: .before(b), among: stored)
        let end = SidebarDropOrder.writes(moving: d, to: .end, among: stored)
        let beforeUnordered = SidebarDropOrder.writes(moving: d, to: .before(c), among: stored)
        let first = SidebarDropOrder.writes(moving: d, to: .before(a), among: stored)
        let reorder = SidebarDropOrder.writes(moving: b, to: .before(a), among: stored)

        // Assert
        #expect(between.map(\.room) == [d] && between.map(\.order) == [0.5])
        #expect(end.map(\.room) == [d] && end.map(\.order) == [0.875])
        #expect(beforeUnordered.map(\.room) == [d] && beforeUnordered.map(\.order) == [0.875])
        #expect(first.map(\.room) == [d] && first.map(\.order) == [0.125])
        #expect(reorder.map(\.room) == [b] && reorder.map(\.order) == [0.125])
    }

    /// A drop before a first room at 0, or between equal neighbours, spreads the ordered rooms over (0, 1) with the
    /// moved room in its place, writing only the rooms whose order changes.
    @Test func noNumberBetweenNeighboursSpreadsWritingOnlyChangedRooms() throws {
        // Arrange
        let (a, b, c, d) = (try RoomId("!a:x.org"), try RoomId("!b:x.org"), try RoomId("!c:x.org"), try RoomId("!d:x.org"))
        let atZero: [(room: RoomId, order: Double?)] = [(a, 0), (b, 0.5)]
        let equal: [(room: RoomId, order: Double?)] = [(a, 0.25), (b, 0.5), (c, 0.5)]

        // Act
        let beforeZero = SidebarDropOrder.writes(moving: d, to: .before(a), among: atZero)
        let betweenEqual = SidebarDropOrder.writes(moving: d, to: .before(c), among: equal)

        // Assert
        #expect(beforeZero.map(\.room) == [d, a, b])
        #expect(beforeZero.map(\.order) == [0.25, 0.5, 0.75])
        #expect(betweenEqual.map(\.room) == [a, b, d, c])
        #expect(betweenEqual.map(\.order) == [0.2, 0.4, 0.6, 0.8])
        #expect(SidebarDropOrder.writes(moving: d, to: .before(b), among: [(a, 0.25), (b, 0.5)]).map(\.room) == [d])
    }

    /// The renumbering leaves a room alone whose order is already the spread's: at the end of a section whose last room
    /// sits at 1, A is already at the spread's 0.25 and is not written.
    @Test func spreadSkipsRoomsAlreadyInPlace() throws {
        // Arrange
        let (a, b, d) = (try RoomId("!a:x.org"), try RoomId("!b:x.org"), try RoomId("!d:x.org"))
        let stored: [(room: RoomId, order: Double?)] = [(a, 0.5), (b, 0.5)]

        // Act
        let writes = SidebarDropOrder.writes(moving: d, to: .before(b), among: stored)

        // Assert
        #expect(writes.map(\.room) == [a, d, b])
        #expect(writes.map(\.order) == [0.25, 0.5, 0.75])
        #expect(SidebarDropOrder.writes(moving: d, to: .end, among: [(a, 0.25), (b, 1)]).map(\.room) == [b, d])
    }

    /// Each swipe is on its edge with 3.4.5's title, symbol and colour; Leave in the destructive style with no symbol.
    @Test func swipesCarryTheirEdgeWordsAndSymbols() {
        // Arrange
        let kinds = RowSwipeKind.allCases

        // Act
        let actions = kinds.map { RowSwipe($0) {}.rowAction() }

        // Assert
        #expect(kinds.map(\.edge) == [.leading, .leading, .trailing, .trailing, .trailing])
        #expect(actions.map(\.title) == ["Mark as Read", "Mark as Unread", "Hide Alerts", "Show Alerts", "Leave"])
        #expect(kinds.map { $0.symbol?.rawValue } == ["message.fill", "message.badge.filled.fill", "bell.slash.fill", "bell.fill", nil])
        #expect(actions.map(\.style) == [.regular, .regular, .regular, .regular, .destructive])
        #expect(actions.prefix(4).allSatisfy { $0.image != nil })
        #expect(actions.map(\.backgroundColor).prefix(4) == [.systemBlue, .systemBlue, .systemIndigo, .systemIndigo])
    }
}
