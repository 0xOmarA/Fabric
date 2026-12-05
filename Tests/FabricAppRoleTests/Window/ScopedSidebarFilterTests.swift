import AppKit
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Testing

/// A filtered space still offers the account’s tags and a way to clear its empty result.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ScopedSidebarFilterTests {
    /// A tag that matches no room in the chosen space stays checked and clearable there.
    @Test func theActiveTagStaysReachableInAnEmptySpace() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, space: "Reading", spaceChildren: [0]) { scene, account in
            try await scene.tag(try RoomId("!room1:fabric.test"), ["u.Research", "u.Reference"], in: account.key)
        }
        let list = open.session.list
        await open.scene.settle { open.rooms.allSatisfy { room in list.displayed.contains { $0.id == room } } }
        list.select(nil)
        list.setFilter(SidebarFilter(tag: "Research"))
        let space = try RoomId("!space:fabric.test")

        // Act
        open.session.listModel.setFilter(.space(space))
        await open.scene.settle {
            if case .space(let shown, _, _) = list.scope { return shown == space && list.shownRooms.isEmpty }
            return false
        }
        let choices = try #require(list.filterMenu().items.first?.submenu)
        let tags = choices.items.drop { $0.title != L10n.listFilterByTag() }.dropFirst()
        let checked = tags.filter { $0.state == .on }.map(\.title)
        let titles = tags.map(\.title)
        let empty = try #require(list.view.subviews.compactMap { $0 as? SidebarEmptyFilterView }.first)
        try #require(empty.button).performClick(nil)
        await open.scene.settle { list.shownRooms.contains(open.rooms[0]) }
        let isOn = list.filter.isOn
        await open.close()

        // Assert
        #expect(titles == ["Reference", "Research"] && checked == ["Research"])
        #expect(!isOn)
    }
}
