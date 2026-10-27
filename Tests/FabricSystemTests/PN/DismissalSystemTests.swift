import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Invites at the presenter boundary (PN 1.7.3, 1.7.8; PN-S21): an invite is presented once, from its stripped state.
@Suite(.serialized, .scratchDirectory)
struct DismissalSystemTests {

    /// The name `sharedRoom` gives the flush room. Its own invite may be posted (and withdrawn at the join) when the
    /// agent syncs between the setup's invite and join, which is right and not what this test counts.
    private static let flushRoomName = "Shared"

    /// PN-S21: with only the agent running, an invite is posted once with the inviter's name and the room's name from
    /// the invite's stripped state, and no `/context` or `/event` request is made for it; an invite and the user's join
    /// that arrive in one gappy batch after an outage post no invite.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func inviteNotifiesOnceFromStrippedStateWithoutFetch() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("invited", through: agent)
            let bob = try await scenario.peer("bob")
            let flushRoom = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)
            let mark = try await scenario.logMark()

            // Act
            _ = try await bob.createRoom(name: "Stripped Room S21", encryption: .plain, invite: [account.user.userID])
            let invite = try await center.waitForAdd("the invite notification") { $0.kind == .invite && !$0.text.contains(Self.flushRoomName) }
            let fetches = try await scenario.proxy.log(since: mark).filter { $0.path.contains("/context/") || $0.path.contains("/event/") }
            let offline = try await Offline.begin(scenario, account: account, through: agent) { try await bob.sendText("flush-s21", to: flushRoom) }
            let gappy = try await bob.createRoom(name: "Gappy Room S21", encryption: .plain, invite: [account.user.userID])
            try await SecondSession.login(account.user, in: scenario).join(gappy)
            _ = try await bob.sendBurst(25, prefix: "gappy-s21", to: gappy)
            try await offline.end(waking: [agent])
            try await scenario.waitForJoined([gappy], account: account, through: agent)
            let marker = try await bob.sendText("marker-s21", to: flushRoom)
            try await scenario.waitForPlaced([marker], account: account, through: agent)
            let invites = try center.adds(of: .invite).filter { !$0.text.contains(Self.flushRoomName) }

            // Assert
            #expect(invites.identifiers.count == 1)
            #expect(invite.text.contains("Stripped Room S21"))
            #expect(invite.text.contains(String(bob.account.userID.rawValue.dropFirst().prefix { $0 != ":" })))
            #expect(fetches.isEmpty)
            #expect(!invites.contains { $0.text.contains("Gappy Room S21") })
        }
    }
}
