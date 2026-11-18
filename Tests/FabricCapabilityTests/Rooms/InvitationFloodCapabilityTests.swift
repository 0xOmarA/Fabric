import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A flood of invitations at tuwunel (hostile-input B17): a second account invites the account to three rooms; Block…
/// on one invitation's bar, confirmed, puts the inviter on the account's ignore list at the server and declines that
/// invitation, and the window lists none of the three any more.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct InvitationFloodCapabilityTests {
    /// Mallory invites the account to three rooms; Block… on the first: tuwunel holds Mallory in the account's
    /// `m.ignored_user_list` and the account's leave in the first room, and the list holds none of the invitations.
    @Test func blockingAnInviterIgnoresThemAtTuwunelAndClearsTheirInvitations() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let me = try await scenario.server.registerUser(prefix: "me")
            let mallory = try await scenario.server.registerUser(prefix: "mallory")
            var rooms: [RoomId] = []
            for index in 0..<3 {
                rooms.append(try await scenario.server.createRoom(as: mallory, CapabilityRoomSetup(name: "Free stuff \(index)", invite: [me.userID])))
            }
            let app = try await scenario.launchApp()
            _ = try await app.signIn(me)
            for room in rooms.dropFirst() {
                try await app.settle("every invitation listed", until: { (try? app.session.listModel.content.items.contains { $0.id == room }) == true })
            }
            let bar = try await app.openInvite(rooms[0])

            // Act
            await app.act { bar.block(nil) }
            try await app.settle("the invitations gone from the list", until: {
                (try? app.session.listModel.content.items.contains { rooms.contains($0.id) }) == false
            })
            try await app.settle("the first invitation declined at tuwunel", untilAsync: {
                let member = try? await scenario.server.membership(of: me.userID, in: rooms[0], as: mallory)
                return member?.string("membership") == "leave"
            })

            // Assert
            let user = me.userID.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? me.userID.rawValue
            let path = "/_matrix/client/v3/user/\(user)/account_data/m.ignored_user_list"
            let response = try await scenario.server.tenant.request(RawAdminRequest(method: .get, path: path), as: me).requiring(status: 200..<300, path: path)
            let ignored = String(decoding: try response.document().root.member("ignored_users").raw.bytes, as: UTF8.self)
            let question = app.prompts.confirmations.last
            #expect(ignored.contains(mallory.userID.rawValue), "\(ignored)")
            #expect(question?.message.contains(mallory.userID.rawValue) == true)
        }
    }
}
