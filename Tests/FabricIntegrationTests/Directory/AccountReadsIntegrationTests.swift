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
    @Test(.reservedServerSlots(1))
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
                    PusherSummary(
                        identity: PusherIdentity(appId: "org.example.fabrictest", pushkey: PusherKey("device-key-1")), kind: "http",
                        appName: UserText("Fabric Test App"), deviceName: UserText("Test Phone"), language: "en")
                ])
            #expect(none.isEmpty)
        }
    }

    /// A pusher Bob registered is deleted by the removal intent's request (`"kind": null` with the app ID and push key
    /// the list gave), and the list is empty afterwards.
    @Test(.reservedServerSlots(1))
    func pusherRemovalEmptiesTheListOnTuwunel() async throws {
        try await DirectoryScenario.with(suite: "w122-pusher-removal") { scenario in
            // Arrange
            let request = PostPusherRequest(
                pushkey: "device-key-2", kind: "http", appId: "org.example.fabrictest", appDisplayName: "Fabric Test App", deviceDisplayName: "Test Phone",
                lang: "en", data: PostPusherRequestData(url: "https://push.example.org/_matrix/push/v1/notify", format: .eventIdOnly))
            _ = try await scenario.executor.expect(PostPusher(request: request), as: scenario.bob)
            let listed = try await scenario.bobReader.pushers()
            let identity = try #require(listed.first?.identity)
            let kind = RemovePusherKind(
                device: OwnDevice(user: scenario.bob.userID, device: scenario.bob.deviceID, account: try AccountKey("00112233445566778899aabbccddeeff")),
                sender: try AccountSender(instance: scenario.instance, account: scenario.bob))

            // Act
            _ = try await kind.runRemote(.remove, RemovePusherPayload(command: RemovePusherCommand(identity)), trace: TraceID.random())
            let after = try await scenario.bobReader.pushers()

            // Assert
            #expect(listed.count == 1)
            #expect(after.isEmpty)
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

    /// With a bridge registered (an application service YAML tuwunel loads, answered by FixtureHTTP), the reader
    /// returns the bridge's protocol metadata from the list and from the single lookup, and its locations and users
    /// from the lookups by protocol, whose fields tuwunel forwards to the bridge with the registration's token; an
    /// undeclared protocol is `M_NOT_FOUND`. tuwunel does no namespace routing for the reverse lookups by third-party
    /// alias and user ID and answers them with empty lists whatever the bridges know (its `thirdparty.rs`), so their
    /// non-empty decoding is judged by the specification's examples in `DirectoryReaderTests` (the weaker oracle).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func thirdPartyLookupBehavesAgainstTuwunel() async throws {
        try await BridgeFixture.with(suite: "w122-thirdparty") { scenario, bridge, registration in
            // Arrange
            let reader = scenario.aliceReader
            let expected = try BridgeFixture.expected()

            // Act
            let networks = try await reader.thirdPartyNetworks()
            let network = try await reader.thirdPartyNetwork("irc")
            let unknown = await DirectoryScenario.failure { () async throws(NetworkFailure) in _ = try await reader.thirdPartyNetwork("xmpp") }
            let locations = try await reader.thirdPartyLocations(in: "irc", matching: ["network": "irc.example.org", "channel": "#swift"])
            let users = try await reader.thirdPartyUsers(in: "irc", matching: ["network": "irc.example.org", "nickname": "swiftie"])
            let byAlias = try await reader.thirdPartyLocations(forAlias: "#irc_example.org_#swift:fabric.test")
            let byUserId = try await reader.thirdPartyUsers(forUserId: "@irc_swiftie:fabric.test")
            let forwarded = try bridge.requests()

            // Assert
            #expect(networks == [ThirdPartyNetwork(id: "irc", metadata: expected.metadata)])
            #expect(network == ThirdPartyNetwork(id: "irc", metadata: expected.metadata))
            #expect(unknown == .rejected(.notFound, status: 404))
            #expect(locations == expected.locations)
            #expect(users == expected.users)
            #expect(byAlias.isEmpty)
            #expect(byUserId.isEmpty)
            #expect(BridgeFixture.query(of: "location/irc", in: forwarded) == ["channel": "#swift", "network": "irc.example.org"])
            #expect(BridgeFixture.query(of: "user/irc", in: forwarded) == ["network": "irc.example.org", "nickname": "swiftie"])
            #expect(!forwarded.isEmpty)
            #expect(forwarded.allSatisfy { $0.authorization == "Bearer \(registration.hsToken)" })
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
    @Test(.engineGate(.shared), .reservedServerSlots(1))
    func thirdPartyMembershipBehavesAgainstTuwunel() async throws {
        try await EngineFixture.with(suite: "w122-3pid-invite") { fixture in
            // Arrange
            let owner = try await AdminOwner.acquire(fixture, setup: SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain")))
            let room = try await fixture.createRoom(name: "Invites")
            let invitee = ThirdPartyInvitee(
                identityServer: try IdentityServerURL(validating: "https://identity.example.org"), address: try ThreePidAddress(email: "bob@example.com"))
            let denied = try ErrorCode("M_THREEPID_DENIED")

            // Act
            let outcome = try await owner.running(sync: .off) { _ in
                let intent = try await owner.submit(RoomAdminCommand(.inviteByThirdParty(room, invitee)), lane: .independent)
                let settled = try await owner.settledOnCommits(intent)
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

/// The bridge FixtureHTTP plays for the third-party lookups: one `irc` protocol with one instance and an unknown key,
/// one location and one user, served at the paths of the application service API.
private enum BridgeFixture {
    /// The protocol metadata (the specification's example plus an instance ID and a key no specification defines).
    static let metadata = ##"""
        {"user_fields":["network","nickname"],"location_fields":["network","channel"],"icon":"mxc://example.org/aBcDeFgH",\##
        "field_types":{"network":{"regexp":"([a-z0-9]+\\.)*[a-z0-9]+","placeholder":"irc.example.org"},\##
        "nickname":{"regexp":"[^\\s#]+","placeholder":"username"},"channel":{"regexp":"#[^\\s]+","placeholder":"#foobar"}},\##
        "instances":[{"desc":"Example IRC","icon":"mxc://example.org/JkLmNoPq","fields":{"network":"irc.example.org"},\##
        "network_id":"example","instance_id":"irc-example"}],"org.example.bridge_version":"1.2"}
        """##
    /// The locations a channel lookup finds. tuwunel decodes a location's `fields` into a sorted map and writes them in
    /// key order, so the fixture writes them in that order and the decoded values compare equal member by member.
    static let locations = ##"""
        [{"alias":"#irc_example.org_#swift:fabric.test","protocol":"irc","fields":{"channel":"#swift","network":"irc.example.org"}}]
        """##
    /// The users a nickname lookup finds.
    static let users = ##"""
        [{"userid":"@irc_swiftie:fabric.test","protocol":"irc","fields":{"network":"irc.example.org","nickname":"swiftie"}}]
        """##
    /// Where the application service API puts each answer, below the served folder.
    private static let root = "_matrix/app/v1/thirdparty"

    /// Serves the answers with FixtureHTTP, starts a server whose registration names it as the bridge of `irc`, and
    /// runs `body`; the fixture stops afterwards, also when `body` throws.
    static func with(
        suite: String, _ body: @Sendable (DirectoryScenario, FixtureHTTP, AppserviceRegistration) async throws -> Void
    ) async throws {
        let folder = try TestScratch.newFolder(named: "bridge")
        try write(into: folder)
        let bridge = try await FixtureHTTP.serve(folder)
        do {
            let registration = AppserviceRegistration(id: "fixture", url: try bridge.baseURL, protocols: ["irc"])
            try await DirectoryScenario.with(suite: suite, appservice: .registered(registration)) { scenario in
                try await body(scenario, bridge, registration)
            }
        } catch {
            await bridge.stop()
            throw error
        }
        await bridge.stop()
    }

    /// Writes the three answers into `folder`.
    static func write(into folder: URL) throws {
        for (path, body) in [("protocol/irc", metadata), ("location/irc", locations), ("user/irc", users)] {
            let file = folder.appending(path: "\(root)/\(path)", directoryHint: .notDirectory)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(body.utf8).write(to: file)
        }
    }

    /// The values the reader must return: the served bytes decoded by the same models.
    static func expected() throws -> BridgeAnswers {
        BridgeAnswers(
            metadata: try ThirdPartyProtocol(json: JSONDocument.parse(Array(metadata.utf8)).root),
            locations: try JSONDocument.parse(Array(locations.utf8)).root.elements().map { try ThirdPartyLocation(json: $0) },
            users: try JSONDocument.parse(Array(users.utf8)).root.elements().map { try ThirdPartyUser(json: $0) })
    }

    /// The query of the bridge request to `path`, without the token tuwunel also sends as `access_token`; empty when
    /// the bridge never received such a request.
    static func query(of path: String, in requests: [FixtureRequest]) -> [String: String] {
        guard let request = requests.first(where: { $0.target.hasPrefix("/\(root)/\(path)?") }),
            let items = URLComponents(string: request.target)?.queryItems
        else {
            return [:]
        }
        return Dictionary(items.filter { $0.name != "access_token" }.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
    }
}

/// What the bridge answers, decoded.
private struct BridgeAnswers: Sendable {
    /// The `irc` protocol.
    let metadata: ThirdPartyProtocol
    /// The channel's locations.
    let locations: [ThirdPartyLocation]
    /// The nickname's users.
    let users: [ThirdPartyUser]
}
