import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The sidebar's menus through the production composition (DESIGN.md 3.4.4, 3.5.2): the space menu a tile and the list
/// header open, its items under the gates of the space's Space Info, the Rooms section's Add row's menu, and the Home
/// list's Slack rows with no density item.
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
        return menu.items.filter { !$0.isHidden && !$0.isSeparatorItem && $0.identifier != MenuCard.workspace }.map(\.title)
    }

    /// An admin of a space sees every item of the space menu in Slack's workspace menu's groups; a member without power
    /// sees Browse conversations, Preferences, Space details…, Home's account block (the account, Add account…, Sign
    /// out…) and Leave space…; a guest the same but Browse conversations, which needs a full account (ES 1.4.7), with
    /// Remove guest account… for Sign out…. The tile's menu and the list header's are the same menu.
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
        let accounts = member.window.accountItems().map(\.title) + [L10n.cardAddAccount()]
        let ownedHeader = await Self.shown(member.window.spaceMenu(of: Self.owned), in: member)
        let plainHeader = await Self.shown(member.window.spaceMenu(of: Self.plain), in: member)
        var tiles: [String] = []
        for tile in member.session.rail.tiles where (tile.menu as? SpaceMenu)?.space == Self.plain {
            tiles = await Self.shown(tile.menu, in: member)
        }
        await member.close()
        let guest = try await OpenWindow.launch(rooms: 1, access: .guest) { scene, account in try await spaces(scene, account) }
        await guest.scene.settle { guest.session.rail.tiles.count == 2 }
        let guestAccounts = guest.window.accountItems().map(\.title) + [L10n.cardAddAccount()]
        let guestHeader = await Self.shown(guest.window.spaceMenu(of: Self.plain), in: guest)
        await guest.close()

        // Assert
        #expect(
            ownedHeader == [
                L10n.spaceMenuInviteTo(space: "Owned"), L10n.detailsAddConversations(), L10n.cardBrowseConversations(), L10n.menuPreferences(),
                L10n.cardSpaceSettings(), L10n.cardSpaceDetails(),
            ] + accounts + [L10n.cardSignOut(), L10n.detailsLeaveSpace()])
        #expect(
            plainHeader == [L10n.cardBrowseConversations(), L10n.menuPreferences(), L10n.cardSpaceDetails()] + accounts + [L10n.cardSignOut(), L10n.detailsLeaveSpace()])
        #expect(tiles == plainHeader)
        #expect(accounts.count == 2)
        #expect(guestHeader == [L10n.menuPreferences(), L10n.cardSpaceDetails()] + guestAccounts + [L10n.cardRemoveGuestAccount(), L10n.detailsLeaveSpace()])
    }

    /// The composed list ends Rooms in its Add row, whose menu is Slack's Add channels menu in Fabric's words (the
    /// reference Slack, 2026-12-05): Create a new group or room and Browse public rooms, sending the File menu's New
    /// Group or Room… and Browse Public Rooms… actions to the window's router, with no keys shown.
    @Test func addRoomsRowOffersCreateAndBrowse() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2)
        let list = open.session.list
        await open.scene.settle { list.rows.contains { $0.id == .add(.rooms) } }

        // Act
        let items = list.rowMenu(.add(.rooms))?.items ?? []
        let last = list.rows.last { $0.section == .rooms }?.id
        await open.close()

        // Assert
        #expect(items.map(\.title) == [L10n.sidebarAddRoomsCreate(), L10n.sidebarAddRoomsBrowse()])
        #expect(items.map(\.action) == [FabricMenuAction.newGroupOrRoom.selector, FabricMenuAction.browsePublicRooms.selector])
        #expect(items.allSatisfy { $0.keyEquivalent.isEmpty && $0.target != nil && !$0.isHidden })
        #expect(last == .add(.rooms))
    }

    /// A section heading's menu opens under the section's name, as Slack's section menus do, with its first group under
    /// it in Slack's words (Create a room, Browse rooms) and no rule between them.
    @Test func sectionMenuIsHeadedBySectionName() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2)
        let list = open.session.list
        await open.scene.settle { list.rows.contains { $0.id == .header(.rooms) } }

        // Act
        let heading = list.rows.first { $0.id == .header(.rooms) }
        let items = heading.flatMap(list.rowMenu)?.items ?? []
        await open.close()

        // Assert
        #expect(items.first?.identifier == MenuCard.heading)
        #expect(items.first?.title == SidebarSectionID.rooms.title)
        #expect(items.dropFirst().prefix(2).map { $0.action } == [FabricMenuAction.newGroupOrRoom.selector, FabricMenuAction.browsePublicRooms.selector])
        #expect(items.dropFirst().prefix(2).map(\.title) == [L10n.cardCreateRoom(), L10n.cardBrowseRooms()])
    }

    /// The Home list draws Slack's rows (DESIGN.md 3.4.4, round 3 of the Slack match): one-line 28 pt rows, never the
    /// list with previews, also over rooms whose latest message would give a preview; and the View menu offers no
    /// density item, since View › Use Compact Rows is retired with the Home list's standard rows.
    @Test func homeListDrawsSlacksRowsAndOffersNoDensityItem() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        let list = open.session.list
        await open.scene.settle { list.rows.contains { if case .room = $0 { true } else { false } } }

        // Act
        let heights = list.rows.indices.compactMap { index -> CGFloat? in
            guard case .room = list.rows[index] else {
                return nil
            }
            return list.tableView(list.table, heightOfRow: index)
        }
        let previews = list.rows.compactMap { row -> RoomPreview? in if case .room(let item, _) = row { item.preview } else { nil } }
        let view = try #require(open.window.menuBar.menu(.view))
        let titles = view.items.map(\.title)
        await open.close()

        // Assert
        #expect(heights.count == 2 && heights.allSatisfy { $0 == 28 }, "\(heights)")
        #expect(previews.contains { if case .text = $0 { true } else { false } }, "the rooms carry no preview the list could show: \(previews)")
        #expect(!titles.contains("Use Compact Rows"))
    }
}
