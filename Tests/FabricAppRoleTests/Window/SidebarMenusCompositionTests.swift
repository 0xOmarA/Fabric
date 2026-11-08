import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The sidebar's menus through the production composition (DESIGN.md 3.4.4, 3.5.2): the space menu a tile and the list
/// header open, its items under the gates of the space's Space Info, and View › Use Compact Rows.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SidebarMenusCompositionTests {
    /// The space the account administers.
    nonisolated static let owned = try! RoomId("!owned:fabric.test")
    /// The space where the account has no power.
    nonisolated static let plain = try! RoomId("!plain:fabric.test")

    /// The titles `menu` shows once its gates are read (every space here is joined, so Leave Space… shows then): it is
    /// asked to update as AppKit asks when it opens.
    static func shown(_ menu: NSMenu?, in open: OpenWindow) async -> [String] {
        guard let menu = menu as? SpaceMenu else {
            return []
        }
        menu.delegate?.menuNeedsUpdate?(menu)
        await open.scene.settle { menu.gates?.leave == true }
        return menu.items.filter { !$0.isHidden && !$0.isSeparatorItem }.map(\.title)
    }

    /// An admin of a space sees every item of the space menu; a member without power sees Space Details…, Browse
    /// Conversations and Leave Space…; a guest the same but Browse Conversations, which needs a full account (ES 1.4.7).
    /// The tile's menu and the list header's are the same menu.
    @Test func spaceMenuFollowsSpaceInfoGates() async throws {
        // Arrange
        let admin = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100,"@me:fabric.test":100}}"#)
        let none = SceneState(
            type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100},"users_default":0,"invite":50,"state_default":50,"events_default":0}"#)
        let spaces = { (scene: AppScene, account: RegisteredAccount) in
            try await scene.join(
                [
                    SceneRoom(room: Self.owned, name: "Owned", children: [try RoomId("!room0:fabric.test")], state: [admin]),
                    SceneRoom(room: Self.plain, name: "Plain", children: [try RoomId("!room0:fabric.test")], state: [none]),
                ], in: account.key)
        }
        let member = try await OpenWindow.launch(rooms: 1) { scene, account in try await spaces(scene, account) }
        await member.scene.settle { member.session.rail.tiles.count == 2 }

        // Act
        let ownedHeader = await Self.shown(member.window.spaceMenu(of: Self.owned), in: member)
        let plainHeader = await Self.shown(member.window.spaceMenu(of: Self.plain), in: member)
        var tiles: [String] = []
        for tile in member.session.rail.tiles where (tile.menu as? SpaceMenu)?.space == Self.plain {
            tiles = await Self.shown(tile.menu, in: member)
        }
        await member.close()
        let guest = try await OpenWindow.launch(rooms: 1, access: .guest) { scene, account in try await spaces(scene, account) }
        await guest.scene.settle { guest.session.rail.tiles.count == 2 }
        let guestHeader = await Self.shown(guest.window.spaceMenu(of: Self.plain), in: guest)
        await guest.close()

        // Assert
        #expect(
            ownedHeader == [
                L10n.menuSpaceDetails(), L10n.spaceMenuBrowse(), L10n.detailsInvitePeople(), L10n.detailsAddConversations(), L10n.spaceMenuSettings(),
                L10n.detailsLeaveSpace(),
            ])
        #expect(plainHeader == [L10n.menuSpaceDetails(), L10n.spaceMenuBrowse(), L10n.detailsLeaveSpace()])
        #expect(tiles == plainHeader)
        #expect(guestHeader == [L10n.menuSpaceDetails(), L10n.detailsLeaveSpace()])
    }

    /// View › Use Compact Rows is answered once an account is shown: checked while rows are compact (the default), it
    /// switches the list to standard rows and back, unchecked between, and keeps the choice in the window's
    /// preferences.
    @Test func useCompactRowsSwitchesTheListsDensity() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let window = open.window
        let item = try #require(ExportLogsMenuTests.items(of: window.menuBar.menu).first { $0.action == FabricMenuAction.toggleCompactRows.selector })
        let read = { () -> (Bool, NSControl.StateValue, RoomListDensity, Bool) in
            let enabled = window.router.validateMenuItem(item)
            return (enabled, item.state, open.session.list.density, window.parts.preferences.compactRows)
        }

        // Act
        let initial = read()
        window.router.perform(.toggleCompactRows, sender: item)
        let standard = read()
        window.router.perform(.toggleCompactRows, sender: item)
        let compact = read()
        await open.close()

        // Assert
        #expect(initial == (true, .on, .compact, true))
        #expect(standard == (true, .off, .standard, false))
        #expect(compact == (true, .on, .compact, true))
    }
}
