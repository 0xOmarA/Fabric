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

/// The account-level reads and requests against tuwunel (`pusher.yaml`, `openid.yaml`, `support.yaml`,
/// `filter.yaml`, `third_party_lookup.yaml`, `third_party_membership.yaml`): what a real server answers to the
/// requests Fabric's reader builds.
@Suite(.scratchDirectory)
struct AccountReadsIntegrationTests {
    /// A pusher another client registered is listed with its application and device names; an account without any
    /// lists none.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func pusherBehavesAgainstTuwunel() async throws {
        try await DirectoryScenario.with(suite: "w122-pusher") { scenario in
            // Arrange
            let request = PostPusherRequest(
                pushkey: "device-key-1", kind: "http", appId: "org.example.fabrictest", appDisplayName: "Fabric Test App", deviceDisplayName: "Test Phone", lang: "en",
                data: PostPusherRequestData(url: "https://push.example.org/_matrix/push/v1/notify", format: .eventIdOnly))
            _ = try await scenario.executor.expect(PostPusher(request: request), as: scenario.bob)

            // Act
            let listed = try await scenario.bobReader.pushers()
            let none = try await scenario.aliceReader.pushers()

            // Assert
            #expect(
                listed == [
                    PusherSummary(kind: "http", appId: "org.example.fabrictest", appName: UserText("Fabric Test App"), deviceName: UserText("Test Phone"), language: "en")
                ])
            #expect(none.isEmpty)
        }
    }

    /// An OpenID token is minted for the account's own user with the server's name and a lifetime, and the server
    /// refuses one asked for another user (tuwunel answers 400 `M_INVALID_PARAM`).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func openidBehavesAgainstTuwunel() async throws {
        try await DirectoryScenario.with(suite: "w122-openid") { scenario in
            // Arrange
            let key = try AccountKey("00112233445566778899aabbccddeeff")
            let sender = try AccountSender(instance: scenario.instance, account: scenario.alice)

            // Act
            let token = try await scenario.aliceReader.requestOpenIdToken()
            let foreign = await DirectoryScenario.failure { () async throws(NetworkFailure) in
                _ = try await sender.send(RequestOpenIdToken(userId: scenario.bob.userID, content: JSONObject()), scope: .account(key), options: SendOptions(trace: .random()))
            }

            // Assert
            #expect(token.matrixServerName == scenario.instance.serverName)
            #expect(token.tokenType == "Bearer")
            #expect(token.expiresIn > 0)
            #expect(foreign == .rejected(.invalidParam, status: 400))
        }
    }

    /// A server that publishes no support contact answers `M_NOT_FOUND`, which stays typed. The harness cannot
    /// configure a support document, so the positive path is judged by the specification's own example in
    /// `DirectoryReaderTests` (the weaker oracle).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func supportBehavesAgainstTuwunel() async throws {
        try await DirectoryScenario.with(suite: "w122-support") { scenario in
            // Arrange
            let reader = scenario.aliceReader

            // Act
            let failure = await DirectoryScenario.failure { () async throws(NetworkFailure) in _ = try await reader.supportContacts() }

            // Assert
            #expect(failure == .rejected(.notFound, status: 404))
        }
    }

    /// The server's own bridges are listed (a server with none lists none), a lookup of an unknown protocol is
    /// `M_NOT_FOUND`, and the lookups by third-party alias and user ID answer lists.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func thirdPartyLookupBehavesAgainstTuwunel() async throws {
        try await DirectoryScenario.with(suite: "w122-thirdparty") { scenario in
            // Arrange
            let reader = scenario.aliceReader

            // Act
            let networks = try await reader.thirdPartyNetworks()
            let locations = try await reader.thirdPartyLocations(forAlias: "#irc_swift:example.net")
            let unknown = await DirectoryScenario.failure { () async throws(NetworkFailure) in _ = try await reader.thirdPartyNetwork("irc") }
            let users = try await reader.thirdPartyUsers(forUserId: "@irc_nick:example.net")

            // Assert
            #expect(networks.isEmpty)
            #expect(locations.isEmpty)
            #expect(users.isEmpty)
            #expect(unknown == .rejected(.notFound, status: 404))
        }
    }

    /// A stored filter is named by the ID the server gives and read back as stored.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func filterBehavesAgainstTuwunel() async throws {
        try await DirectoryScenario.with(suite: "w122-filter") { scenario in
            // Arrange
            let wanted = try DefineFilterRequest(json: JSONDocument.parse(Array(#"{"room":{"timeline":{"limit":7}}}"#.utf8)).root)

            // Act
            let identifier = try await scenario.aliceReader.defineFilter(wanted)
            let read = try await scenario.aliceReader.filter(identifier)

            // Assert
            #expect(!identifier.rawValue.isEmpty)
            #expect(read.room?.timeline?.limit == 7)
        }
    }

    /// An invitation by a third-party identifier is refused by tuwunel with `M_THREEPID_DENIED`, and the intent fails
    /// with that code instead of retrying.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func thirdPartyMembershipBehavesAgainstTuwunel() async throws {
        try await EngineFixture.with(suite: "w122-3pid-invite") { fixture in
            // Arrange
            let owner = try await AdminOwner.acquire(fixture, setup: SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain")))
            let room = try await fixture.createRoom(name: "Invites")
            let invitee = ThirdPartyInvitee(identityServer: "identity.example.org", identityToken: "idtoken", medium: "email", address: "bob@example.com")
            let denied = try ErrorCode("M_THREEPID_DENIED")

            // Act
            let outcome = try await owner.running(sync: .off) { _ in
                let intent = try await owner.submit(RoomAdminCommand(.inviteByThirdParty(room, invitee)), lane: .independent)
                let settled = try await owner.settled(intent, "the invitation settles")
                return InviteOutcome(settled: settled, reason: try await owner.terminalReason(of: intent))
            }
            await owner.release()

            // Assert
            #expect(outcome.settled == .failed)
            #expect(outcome.reason == .some(.known(.rejected(denied))))
        }
    }
}

/// What the invitation test saw.
private struct InviteOutcome: Sendable {
    /// How the intent ended.
    let settled: IntentSettlement
    /// Why it failed.
    let reason: ReasonColumn<TerminalReason>?
}
