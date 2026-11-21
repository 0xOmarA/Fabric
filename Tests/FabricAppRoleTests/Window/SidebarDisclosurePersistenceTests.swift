import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A sidebar keeps each account and space’s independent disclosure choices.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SidebarDisclosurePersistenceTests {
    /// Collapsing one space leaves another space and Home open and survives reopening the preferences.
    @Test func collapsingOneSpaceSurvivesReopeningPreferences() async throws {
        // Arrange
        let name = "sidebar-disclosure-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let space = try RoomId("!space:fabric.test")
        let otherSpace = try RoomId("!walking:fabric.test")
        let secondRoom = try RoomId("!room1:fabric.test")
        let open = try await OpenWindow.launch(rooms: 2, space: "Reading", spaceChildren: [0]) { scene, account in
            try await scene.join([SceneRoom(room: otherSpace, name: "Walking", children: [secondRoom])], in: account.key)
        }
        let otherAccount = try AccountKey("ffffffffffffffffffffffffffffffff")
        let list = open.session.list
        let model = open.session.listModel
        let firstPreferences = DefaultsWindowPreferences(defaults: defaults)
        list.rememberDisclosure(firstPreferences.sidebarDisclosure(for: open.account.key))
        await open.scene.settle { list.shownRooms.contains(open.rooms[1]) }

        // Act
        model.setFilter(.space(space))
        await open.scene.settle { !list.shownRooms.contains(open.rooms[1]) && list.shownRooms.contains(open.rooms[0]) }
        list.toggle(.rooms)
        let collapsedInSpace = list.collapsed.contains(.rooms)
        model.setFilter(.space(otherSpace))
        await open.scene.settle { list.shownRooms.contains(secondRoom) && !list.shownRooms.contains(open.rooms[0]) }
        let collapseLeakedSpace = list.collapsed.contains(.rooms)
        model.setFilter(.all)
        await open.scene.settle { list.scope == .account && list.shownRooms.contains(secondRoom) }
        let collapseLeakedHome = list.collapsed.contains(.rooms)
        let reopened = DefaultsWindowPreferences(defaults: try #require(UserDefaults(suiteName: name)))
        list.rememberDisclosure(reopened.sidebarDisclosure(for: otherAccount))
        model.setFilter(.space(space))
        await open.scene.settle { !list.shownRooms.contains(open.rooms[1]) && list.shownRooms.contains(open.rooms[0]) }
        let collapseLeakedAccount = list.collapsed.contains(.rooms)
        list.rememberDisclosure(reopened.sidebarDisclosure(for: open.account.key))
        let restoredInSpace = list.collapsed.contains(.rooms)
        await open.close()

        // Assert
        #expect(collapsedInSpace && restoredInSpace)
        #expect(!collapseLeakedSpace && !collapseLeakedHome && !collapseLeakedAccount)
    }
}
