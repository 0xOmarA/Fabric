import AppKit
import FabricAPI
import FabricAccount
@testable import FabricAppRole
import FabricCore
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Room Settings' window cards draw only from their newest load (the once-and-order audit's T-14): loads overlap (a change
/// of the room's state, an edit's answer, Show More), and a load that read the room before a change and ends after the
/// load the change started would draw what the room held earlier, over the newer cards, until something loads again.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomAdminLoadOrderCompositionTests {
    /// A load that read the room's Blocked Servers before a server was added, held until a newer load drew the added
    /// server, ends without drawing: the card still shows the added server.
    @Test func anOlderLoadThatEndsLastDoesNotDrawOverANewerOne() async throws {
        // Arrange
        let acl = SceneState(type: "m.room.server_acl", content: #"{"allow":["*"],"deny":["old.example"]}"#)
        let open = try await OpenWindow.launch(
            rooms: 1, messages: 1, state: [0: [ServerACLCardsCompositionTests.levels(#"{"@me:fabric.test":100}"#), acl]])
        let tab = try await ServerACLCardsCompositionTests.openSettings(of: open, until: L10n.roomAdminBlockedServersTitle())
        let room = try #require(open.window.details.room)
        let gate = HeldGate()
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        var heldEnded = false
        open.window.loadRoomAdmin(into: tab, room: room, session: open.session)
        let held = open.window.details.adminLoads
        open.window.details.adminCardsRead = { load in
            guard load == held else {
                return
            }
            await gate.pass()
            heldEnded = true
        }
        await open.scene.settle { gate.waiting == 1 }
        func blocked() -> [String] {
            ServerACLCardsCompositionTests.card(L10n.roomAdminBlockedServersTitle(), in: tab).map(ServerACLCardsCompositionTests.words(in:)) ?? []
        }

        // Act
        let change = #"{"type":"m.room.server_acl","state_key":"","sender":"@me:fabric.test","event_id":"$acl2:fabric.test","origin_server_ts":1700000400000,"content":{"allow":["*"],"deny":["old.example","new.example"]}}"#
        open.scene.transport.answerOnce(
            .get, "/_matrix/client/v3/sync", status: 200,
            body: #"{"next_batch":"s-acl-change","rooms":{"join":{"!room0:fabric.test":{"timeline":{"events":[\#(change)],"limited":false}}}}}"#)
        await open.scene.settle { blocked().contains("new.example") }
        let newer = blocked()
        gate.release()
        await open.scene.settle { heldEnded }
        _ = await open.scene.rest()
        let after = blocked()
        await open.close()

        // Assert
        #expect(newer.contains("new.example"), "\(newer)")
        #expect(after.contains("new.example"), "the older load drew over the newer one: \(after)")
    }
}
