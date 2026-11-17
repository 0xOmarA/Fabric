import AppKit
import FabricAPI
import FabricAccount
@testable import FabricAppRole
import FabricCore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Room Settings' Upgrade Conversation…, answered by the server: the window opens the new room only while the person is
/// still at the old one (the once-and-order audit's T-16: it closed whatever details were open when the answer came,
/// another room's with an edit in progress included), and the upgrade confirmed in the instant before Quit stays queued.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomUpgradeAnswerCompositionTests {
    /// The upgrade request of the scene's first room.
    static let upgrade = "/_matrix/client/v3/rooms/!room0:fabric.test/upgrade"
    /// The server's answer naming the replacement.
    static let answer = #"{"replacement_room":"!next:fabric.test"}"#

    /// A window whose first room's Settings tab offers Upgrade Conversation…, the server's upgrade request held.
    static func launch() async throws -> (OpenWindow, RoomSettingsTabController) {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, state: [0: [RoomAdminCardsReleaseCompositionTests.admin]]) { scene, account in
            try await scene.recordFacts(versions: ["v1.15"], capabilities: RoomAdminCardsReleaseCompositionTests.capabilities, of: account.key)
            scene.transport.answer(
                .get, pathPrefix: "/_matrix/client/v3/rooms/!room0:fabric.test/state/m.room.tombstone", status: 404,
                body: #"{"errcode":"M_NOT_FOUND","error":"Event not found."}"#)
            scene.transport.hold(.post, Self.upgrade)
        }
        let tab = try await ServerACLCardsCompositionTests.openSettings(of: open, until: L10n.roomUpgradeTitle())
        await open.scene.settle {
            ServerACLCardsCompositionTests.card(L10n.roomUpgradeTitle(), in: tab).flatMap { ServerACLCardsCompositionTests.button(L10n.roomUpgradeAction(), in: $0) } != nil
        }
        return (open, tab)
    }

    /// Presses Upgrade Conversation… in `tab` (its question is confirmed) and settles until the request left.
    static func upgrade(in tab: RoomSettingsTabController, of open: OpenWindow) async throws {
        let card = try #require(ServerACLCardsCompositionTests.card(L10n.roomUpgradeTitle(), in: tab))
        try #require(ServerACLCardsCompositionTests.button(L10n.roomUpgradeAction(), in: card)).performClick(nil)
        await open.scene.settle { open.scene.transport.count(.post, Self.upgrade) == 1 }
    }

    /// The person went on to another conversation and opened its details: the server's answer leaves them there, the
    /// details open.
    @Test func anAnswerWhileAnotherRoomsDetailsShowLeavesThemOpen() async throws {
        // Arrange
        let (open, tab) = try await Self.launch()
        try await Self.upgrade(in: tab, of: open)
        let other = try RoomId("!room1:fabric.test")
        try await open.showRoomWithRows(open.rooms[1])
        open.window.openConversationDetails(tab: .about)
        await open.scene.settle { open.window.details.room == other && open.window.details.sheet != nil }

        // Act
        open.scene.transport.answerOnce(.post, Self.upgrade, status: 200, body: Self.answer)
        _ = await open.scene.rest()
        let room = open.window.details.room
        let sheet = open.window.details.sheet
        let shown = open.session.shownRoom
        await open.close()

        // Assert
        #expect(room == other && sheet != nil, "the upgrade's answer closed another room's details")
        #expect(shown == other, "the upgrade's answer took the person away from the conversation they went to")
    }

    /// Still at the old room: the server's answer closes its details for the new room.
    @Test func anAnswerAtTheOldRoomClosesItsDetails() async throws {
        // Arrange
        let (open, tab) = try await Self.launch()
        try await Self.upgrade(in: tab, of: open)

        // Act
        open.scene.transport.answerOnce(.post, Self.upgrade, status: 200, body: Self.answer)
        await open.scene.settle { open.window.details.sheet == nil }
        let sheet = open.window.details.sheet
        await open.close()

        // Assert
        #expect(sheet == nil, "the old room's details stayed open after its upgrade")
    }

    /// Upgrade Conversation… confirmed and Quit at once, before the server answered: the upgrade stays queued for the
    /// next owner.
    @Test func anUpgradeConfirmedBeforeQuitIsQueued() async throws {
        // Arrange
        let (open, tab) = try await Self.launch()
        let card = try #require(ServerACLCardsCompositionTests.card(L10n.roomUpgradeTitle(), in: tab))
        let button = try #require(ServerACLCardsCompositionTests.button(L10n.roomUpgradeAction(), in: card))

        // Act
        button.performClick(nil)
        let end = await open.scene.quit(open.composition, run: open.run)
        let kinds = try await QuitKeepsConfirmedActsCompositionTests.kinds(afterRelaunching: open, until: RoomAdminKind.id.rawValue)

        // Assert
        #expect(end == .quit)
        #expect(kinds.contains(RoomAdminKind.id.rawValue), "the upgrade was lost at quit: \(kinds)")
    }
}
