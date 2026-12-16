import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

@Suite(.scratchDirectory)
struct AccountReadsIntegrationTests {
    /// An OpenID token is minted for the account's own user with the server's name and a lifetime, and the server
    /// refuses one asked for another user (tuwunel answers 400 `M_INVALID_PARAM`).
    @Test
    func openidBehavesAgainstTuwunel() async throws {
        try await DirectoryScenario.with { scenario in
            let key = try AccountKey("00112233445566778899aabbccddeeff")
            let sender = try AccountSender(server: scenario.server, account: scenario.alice)

            let token = try await sender.send(
                RequestOpenIdToken(userId: scenario.alice.userID, content: JSONObject()), scope: .account(key), options: SendOptions(trace: .random())
            ).value
            let foreign = await DirectoryScenario.failure { () async throws(NetworkFailure) in
                _ = try await sender.send(RequestOpenIdToken(userId: scenario.bob.userID, content: JSONObject()), scope: .account(key), options: SendOptions(trace: .random()))
            }

            #expect(token.matrixServerName == scenario.server.serverName)
            #expect(token.tokenType == "Bearer")
            #expect(token.expiresIn > 0)
            #expect(foreign == .rejected(.invalidParam, status: 400))
        }
    }

    /// A server that publishes no support contact answers `M_NOT_FOUND`, which stays typed. The harness cannot
    /// configure a support document, so the positive path is judged by the specification's own example in
    /// `DirectoryReaderTests` (the weaker oracle).
    @Test
    func supportBehavesAgainstTuwunel() async throws {
        try await DirectoryScenario.with { scenario in
            let reader = scenario.aliceReader

            let failure = await DirectoryScenario.failure { () async throws(NetworkFailure) in _ = try await reader.supportContacts() }

            #expect(failure == .rejected(.notFound, status: 404))
        }
    }

    /// An invitation by a third-party identifier is refused by tuwunel with `M_THREEPID_DENIED`, and the intent fails
    /// with that code instead of retrying.
    @Test
    func thirdPartyMembershipBehavesAgainstTuwunel() async throws {
        try await EngineFixture.with { fixture in
            let owner = try await AdminOwner.acquire(fixture, setup: SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain")))
            let room = try await fixture.createRoom(name: "Invites")
            let invitee = ThirdPartyInvitee(
                identityServer: try IdentityServerURL(validating: "https://identity.example.org"), address: try ThreePidAddress(email: "bob@example.com"))
            let denied = try ErrorCode("M_THREEPID_DENIED")

            let outcome = try await owner.running(sync: .off) { _ in
                let intent = try await owner.submit(RoomAdminCommand(.inviteByThirdParty(room, invitee)), lane: .independent)
                let settled = try await owner.settledOnCommits(intent)
                return (settled: settled, reason: try await owner.terminalReason(of: intent))
            }
            await owner.release()

            #expect(outcome.settled == .failed)
            #expect(outcome.reason == .some(.known(.rejected(denied))))
        }
    }
}
