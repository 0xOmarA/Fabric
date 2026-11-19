import FabricAPI
import FabricAccount
import FabricAgentAccess
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNet
import FabricProtocol
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Testing

/// The production facts and reads of agent access (agent access 4.10, 6.0; CR-W12-109) over a composed host's account
/// store, filled by one scripted `/sync`: `ProcessAccountSources`' one resolver (aliases resolved only from the canonical
/// aliases the store's rooms publish, never asked of a server, a room the grant hides answering `conversation_not_found` exactly like an
/// unknown one, room-scoped reads built from the `VisibleRoom` it returns, a media handle's event resolved again at
/// every read), `ProcessGrantRoomVisibility` over the same reading, and `RegistryGrantDirectory.grant`'s mapping of a
/// grant's options to the room filter.
@Suite(.scratchDirectory)
struct ProcessAccountSourcesTests {
    /// A joined room without encryption, room version 10.
    private static let plain = try! RoomId("!plain:fabric.test")
    /// A joined room with `m.room.encryption`, room version 11.
    private static let secret = try! RoomId("!secret:fabric.test")
    /// An invitation whose stripped state has no `m.room.encryption`.
    private static let invitedPlain = try! RoomId("!invitedplain:fabric.test")
    /// An invitation whose stripped state has `m.room.encryption`.
    private static let invitedSecret = try! RoomId("!invitedsecret:fabric.test")
    /// A room the store does not hold.
    private static let unknown = try! RoomId("!unknown:fabric.test")
    /// The canonical alias `plain` publishes.
    private static let lobby = try! RoomAlias("#lobby:fabric.test")
    /// The canonical alias `secret` publishes.
    private static let vault = try! RoomAlias("#vault:fabric.test")
    /// An alias no held room publishes (the homeserver would say it knows none).
    private static let nowhere = try! RoomAlias("#nowhere:fabric.test")

    /// An alias names the one held room whose canonical alias it is, read from the store with no request; an alias no
    /// held room publishes is `conversation_not_found`, with no request either, though the homeserver would answer both
    /// (the review of programs and links, 2026-11-17, rows 3 to 5: the resolver used to ask the account's homeserver,
    /// which asks the alias's server, before the grant was applied).
    @Test func aliasResolvesFromTheStoreToTheRoomThatPublishesIt() async throws {
        // Arrange
        let world = try await SourcesWorld.start(named: "sources-alias")
        let grant = try world.grant(rooms: .everyRoom)

        // Act
        let resolved = try await world.sources.visibleRoom(.alias(Self.lobby), in: Set(FabricAgentAccess.OwnMembership.allCases), under: grant)
        let missing = await Self.failure { () async throws(ToolError) in
            _ = try await world.sources.visibleRoom(.alias(Self.nowhere), in: Set(FabricAgentAccess.OwnMembership.allCases), under: grant)
        }
        let lookups = world.host.server.count(matching: SourcesWorld.directory("lobby")) + world.host.server.count(matching: SourcesWorld.directory("nowhere"))
        await world.stop()

        // Assert
        #expect(resolved == VisibleRoom(resolvedByGrant: Self.plain))
        #expect(missing == .conversationNotFound)
        #expect(lookups == 0)
    }

    /// The registry cannot be read once (busy or damaged): `list_accounts`' standing of the granted account says it is
    /// unavailable, as its doc promises, where a readable registry lists it. Before, a failed read left the account out
    /// of the list, and the program was told it had no such account.
    @Test func anAccountWhoseRegistryCannotBeReadIsListedUnavailable() async throws {
        // Arrange
        let world = try await SourcesWorld.start(named: "sources-unreadable")
        let grant = try world.grant(rooms: .everyRoom)
        let failure = RegistryFailure.store(.constraint(ConstraintName(kind: .storeInvariant, detail: "the registry could not be read")))
        let readable = await world.sources.standing(under: grant)

        // Act
        await world.host.environment.runtime.registry.failReads([failure])
        let unread = await world.sources.standing(under: grant)
        await world.stop()

        // Assert
        #expect(readable != nil)
        #expect(unread == AccountStanding(state: .unavailable, kind: .member, device: nil, capabilities: nil))
    }

    /// Under a grant without encrypted conversations, a joined encrypted room, an invitation whose stripped state shows
    /// encryption and an alias of an encrypted room each answer `conversation_not_found`, exactly what an unknown room
    /// and a room in none of the asked memberships answer; the same rooms are visible under a grant that includes them.
    @Test func roomTheGrantHidesAnswersConversationNotFoundExactlyLikeAnUnknownRoom() async throws {
        // Arrange
        let world = try await SourcesWorld.start(named: "sources-hidden")
        let unencrypted = try world.grant(rooms: .unencryptedOnly)
        let every = try world.grant(rooms: .everyRoom)
        let any = Set(FabricAgentAccess.OwnMembership.allCases)
        let references: [ConversationRef] = [
            .room(Self.secret), .room(Self.invitedSecret), .alias(Self.vault), .room(Self.unknown), .room(Self.plain), .room(Self.invitedPlain),
        ]

        // Act
        var hidden: [ToolError?] = []
        var shown: [ToolError?] = []
        for reference in references {
            hidden.append(await Self.failure { () async throws(ToolError) in _ = try await world.sources.visibleRoom(reference, in: any, under: unencrypted) })
            shown.append(await Self.failure { () async throws(ToolError) in _ = try await world.sources.visibleRoom(reference, in: any, under: every) })
        }
        let joinedOnly = await Self.failure { () async throws(ToolError) in
            _ = try await world.sources.visibleRoom(.room(Self.invitedPlain), in: [.joined], under: every)
        }
        await world.stop()

        // Assert
        #expect(hidden == [.conversationNotFound, .conversationNotFound, .conversationNotFound, .conversationNotFound, nil, nil])
        #expect(shown == [nil, nil, nil, .conversationNotFound, nil, nil])
        #expect(joinedOnly == .conversationNotFound)
    }

    /// The gate's room is the resolver's: `room(_:under:)` answers the room an alias names and refuses a room the grant
    /// hides; the scope carries the grant's filter, and a room-scoped read model built over the returned `VisibleRoom`
    /// reads that room's facts (its room version) and not another room's.
    @Test func roomScopedReadsAreBuiltFromTheResolversVisibleRoom() async throws {
        // Arrange
        let world = try await SourcesWorld.start(named: "sources-reads")
        let grant = try world.grant(rooms: .unencryptedOnly)

        // Act
        let gated = try await world.sources.room(.alias(Self.lobby), under: grant)
        let refused = await Self.failure { () async throws(ToolError) in _ = try await world.sources.room(.room(Self.secret), under: grant) }
        let scope = try await world.sources.scope(under: grant)
        let visible = try await world.sources.visibleRoom(.alias(Self.lobby), in: [.joined], under: grant)
        let version = try await RoomFactsRepository(scope: scope, room: visible).roomVersion()
        await world.stop()

        // Assert
        #expect(gated.room == Self.plain)
        #expect(refused == .conversationNotFound)
        #expect(scope.rooms == .unencryptedOnly)
        #expect(version == .known(.known(.v10)))
    }

    /// The grant view the event hub applies reads the same state: an encrypted room is hidden only when the grant
    /// excludes encrypted conversations, and a room of an account the process cannot read is hidden.
    @Test func grantRoomVisibilityHidesEncryptedRoomsOnlyWhenTheGrantExcludesThem() async throws {
        // Arrange
        let world = try await SourcesWorld.start(named: "sources-visibility")
        let visibility = ProcessGrantRoomVisibility(access: world.access)
        let stranger = try AccountKey("cccccccccccccccccccccccccccccccc")

        // Act
        let secretExcluded = await visibility.visible(Self.secret, on: world.account, encrypted: .excluded)
        let invitedSecretExcluded = await visibility.visible(Self.invitedSecret, on: world.account, encrypted: .excluded)
        let plainExcluded = await visibility.visible(Self.plain, on: world.account, encrypted: .excluded)
        let secretIncluded = await visibility.visible(Self.secret, on: world.account, encrypted: .included)
        let unreadable = await visibility.visible(Self.plain, on: stranger, encrypted: .excluded)
        await world.stop()

        // Assert
        #expect(secretExcluded == false)
        #expect(invitedSecretExcluded == false)
        #expect(plainExcluded == true)
        #expect(secretIncluded == true)
        #expect(unreadable == false)
    }

    /// A verified grant's "Include encrypted conversations" maps to the server's room filter and its "Ask before sending
    /// files" to the file step policy.
    @Test(arguments: [
        GrantMapping(encrypted: .included, files: .ask, rooms: .everyRoom, policy: .askEachTime),
        GrantMapping(encrypted: .excluded, files: .dontAsk, rooms: .unencryptedOnly, policy: .sendWithoutAsking),
    ])
    func verifiedGrantMapsItsOptionsToTheRoomFilter(_ mapping: GrantMapping) throws {
        // Arrange
        let options = GrantOptions(encrypted: mapping.encrypted, asks: .everything, files: mapping.files, sends: .notify, pushes: .off)
        let verified = VerifiedGrant(
            client: SourcesWorld.client, account: try AccountKey("dddddddddddddddddddddddddddddddd"), generation: 3,
            body: GrantBody(scope: .read, options: options, consentedClasses: [], grantedAt: nil))

        // Act
        let grant = RegistryGrantDirectory.grant(verified, user: try UserId("@alice:fabric.test"))

        // Assert
        #expect(grant.rooms == mapping.rooms)
        #expect(grant.files == mapping.policy)
        #expect(grant.generation == 3)
    }

    /// A media handle's event is resolved again at every read (4.6, 4.8, 4.10 "Mid-session"): an image in the plain room
    /// reads its room, one in the encrypted room answers `event_not_found` under a grant without encrypted conversations
    /// (as an event the store does not hold does) and its room under one with them; once the plain room turns
    /// encryption on, the same event answers `event_not_found` under the first grant, with no new request.
    @Test func mediaEventsRoomIsResolvedAgainAtEveryRead() async throws {
        // Arrange
        let world = try await SourcesWorld.start(named: "sources-media")
        let unencrypted = try world.grant(rooms: .unencryptedOnly)
        let every = try world.grant(rooms: .everyRoom)
        let plainImage = try EventId("$image-plain")
        let secretImage = try EventId("$image-secret")
        let nowhere = try EventId("$nowhere")
        try await world.sync(SourcesWorld.images)

        // Act
        let plainBefore = try await world.sources.visibleRoom(ofEvent: plainImage, under: unencrypted)
        let secretHidden = await Self.failure { () async throws(ToolError) in _ = try await world.sources.visibleRoom(ofEvent: secretImage, under: unencrypted) }
        let secretShown = try await world.sources.visibleRoom(ofEvent: secretImage, under: every)
        let unknown = await Self.failure { () async throws(ToolError) in
            _ = try await world.sources.visibleRoom(ofEvent: nowhere, under: every)
        }
        try await world.sync(SourcesWorld.plainTurnsEncryptionOn)
        let plainAfter = await Self.failure { () async throws(ToolError) in _ = try await world.sources.visibleRoom(ofEvent: plainImage, under: unencrypted) }
        await world.stop()

        // Assert
        #expect(plainBefore == VisibleRoom(resolvedByGrant: Self.plain))
        #expect(secretHidden == .eventNotFound)
        #expect(secretShown == VisibleRoom(resolvedByGrant: Self.secret))
        #expect(unknown == .eventNotFound)
        #expect(plainAfter == .eventNotFound)
    }

    /// The resolver names each membership as the store holds it (4.10, 15.3, 15.4): once Alice leaves the plain room and
    /// Bob bans her from the encrypted one, the left room is named among left rooms and its image still resolves to it,
    /// as `read_messages` reads a left room's messages; the banned room is not a left one, so it is not named among left
    /// rooms and its image answers `event_not_found`, while a gate, which asks for every membership, still names it to say
    /// how the account stands there (the breach: knocked, left and banned rooms were all named left, and an image of a
    /// left room answered `event_not_found`).
    @Test func bannedRoomIsNotALeftOne() async throws {
        // Arrange
        let world = try await SourcesWorld.start(named: "sources-banned")
        let every = try world.grant(rooms: .everyRoom)
        let plainImage = try EventId("$image-plain")
        let secretImage = try EventId("$image-secret")
        try await world.sync(SourcesWorld.images)
        try await world.sync(SourcesWorld.plainLeftAndSecretBanned)

        // Act
        let leftRoom = await Self.failure { () async throws(ToolError) in _ = try await world.sources.visibleRoom(.room(Self.plain), in: [.left], under: every) }
        let bannedRoom = await Self.failure { () async throws(ToolError) in _ = try await world.sources.visibleRoom(.room(Self.secret), in: [.left], under: every) }
        let bannedForAGate = await Self.failure { () async throws(ToolError) in
            _ = try await world.sources.visibleRoom(.room(Self.secret), in: [.banned], under: every)
        }
        let leftImage = try await world.sources.visibleRoom(ofEvent: plainImage, under: every)
        let bannedImage = await Self.failure { () async throws(ToolError) in _ = try await world.sources.visibleRoom(ofEvent: secretImage, under: every) }
        await world.stop()

        // Assert
        #expect(leftRoom == nil)
        #expect(bannedRoom == .conversationNotFound)
        #expect(bannedForAGate == nil)
        #expect(leftImage == VisibleRoom(resolvedByGrant: Self.plain))
        #expect(bannedImage == .eventNotFound)
    }

    /// The tool error `body` throws, `nil` when it returns.
    private static func failure(_ body: () async throws(ToolError) -> Void) async -> ToolError? {
        do {
            try await body()
            return nil
        } catch {
            return error
        }
    }
}

/// One case of the grant mapping: the grant's options and the server's form of them.
struct GrantMapping: Sendable, CustomTestStringConvertible {
    /// "Include encrypted conversations".
    let encrypted: EncryptedConversations
    /// "Ask before sending files from this Mac".
    let files: AskFirst
    /// The room filter it maps to.
    let rooms: GrantRoomFilter
    /// The file step policy it maps to.
    let policy: FileStepPolicy

    /// The options' names.
    var testDescription: String { "\(encrypted.rawValue), files \(files)" }
}

/// A composed host whose runtime owns Alice's account, its store filled by one scripted initial `/sync` with two
/// joined rooms (one encrypted) and two invitations (one encrypted), the plain room publishing `#lobby` and the encrypted
/// one `#vault`, and a homeserver whose directory would answer those two and know no other alias, so a look-up the
/// resolver must not make is recorded rather than left waiting.
struct SourcesWorld {
    /// The client the grants name.
    static let client = try! ClientKey(bytes: Array(repeating: 0xC3, count: 16))
    /// The host.
    let host: ComposedHost
    /// The runtime.
    let runtime: ProcessRuntime
    /// Its run.
    let running: Task<Void, Never>
    /// The process's accounts.
    let access: ProcessAccess
    /// Alice's account.
    let account: AccountKey
    /// The sources under test.
    let sources: ProcessAccountSources
    /// The runtime's `/sync` requests, answered by ordinal.
    let syncs: SyncAnswers

    /// Every profile request.
    static let profiles = RequestPattern(.get, pathPrefix: "/_matrix/client/v3/profile/")

    /// `GET /directory/room/#<localpart>:fabric.test`, as the request's path encodes it.
    static func directory(_ localpart: String) -> RequestPattern {
        RequestPattern(.get, "/_matrix/client/v3/directory/room/%23\(localpart)%3Afabric.test")
    }

    /// Starts the world on a scratch folder named `name`.
    static func start(named name: String) async throws -> SourcesWorld {
        let host = try await ComposedHost.build(named: name, HostSettleTests.manualApp)
        let runtime = try ProcessRuntime(environment: host.environment.runtime, agentStatus: host.environment.agentStatus, logouts: host.environment.logouts)
        let access = ProcessAccess(initial: runtime)
        await access.switchTo(ProcessAccess.Episode(runtime: runtime))
        let account = try await HostProvisioner(environment: host.environment).provision(
            ProvisionRequest(
                user: try UserId("@alice:fabric.test"), device: try DeviceId("ALICEDEV"),
                tokens: IssuedTokens(access: AccessToken("token-a"), refresh: .notIssued, lifetime: TokenLifetime(milliseconds: nil), issuedAt: .unknown(.notReportedByServer)),
                homeserver: try HomeserverURL(validating: ComposedHost.homeserver), policy: try ProvisionedSharingPolicy(member: nil)))
        host.server.answerAlways(directory("lobby"), with: .response(.ok(["room_id": "!plain:fabric.test", "servers": ["fabric.test"]])))
        host.server.answerAlways(directory("vault"), with: .response(.ok(["room_id": "!secret:fabric.test", "servers": ["fabric.test"]])))
        host.server.answerAlways(
            directory("nowhere"), with: .response(.matrixError(status: 404, errcode: "M_NOT_FOUND", message: "no such alias")))
        let manual = try host.manual
        let running = manual.activity.root("test.runtime") { await runtime.run() }
        let quiescence = try host.quiescence
        let syncs = SyncAnswers(server: host.server)
        try await syncs.answerNext(with: initialSync)
        try await quiescence.settle(untilExchanges: nil)
        return SourcesWorld(
            host: host, runtime: runtime, running: running, access: access, account: account,
            sources: ProcessAccountSources(access: access, migrations: .empty), syncs: syncs)
    }

    /// A grant of Read on Alice's account with the room filter `rooms`.
    func grant(rooms: GrantRoomFilter) throws -> AccessGrant {
        AccessGrant(
            client: Self.client, account: account, user: try UserId("@alice:fabric.test"), scope: .read, consentedClasses: [], generation: 1,
            rooms: rooms)
    }

    /// Answers the runtime's `/sync` after the ones answered with `body`, requiring that it arrived and that the answer
    /// reached it, and waits until the host is quiescent again.
    func sync(_ body: JSONValue) async throws {
        let quiescence = try host.quiescence
        try await syncs.answerNext(with: body)
        try await quiescence.settle(untilExchanges: nil)
    }

    /// A `/sync` with an image of Bob's in each joined room: `$image-plain` and `$image-secret`.
    static var images: JSONValue {
        [
            "next_batch": "s2",
            "rooms": [
                "join": [
                    "!plain:fabric.test": ["timeline": ["events": [image("$image-plain")], "limited": false]],
                    "!secret:fabric.test": ["timeline": ["events": [image("$image-secret")], "limited": false]],
                ]
            ],
        ]
    }

    /// A `/sync` in which `!plain` turns encryption on (4.10 "Mid-session").
    static var plainTurnsEncryptionOn: JSONValue {
        [
            "next_batch": "s3",
            "rooms": [
                "join": [
                    "!plain:fabric.test": [
                        "timeline": [
                            "events": [state("m.room.encryption", "", ["algorithm": "m.megolm.v1.aes-sha2"], id: "$encryption-plain")], "limited": false,
                        ]
                    ]
                ]
            ],
        ]
    }

    /// A `/sync` in which Alice leaves `!plain` and Bob bans her from `!secret`, each over her join.
    static var plainLeftAndSecretBanned: JSONValue {
        let out = { (id: String, membership: String, sender: String) -> JSONValue in
            [
                "type": "m.room.member", "state_key": "@alice:fabric.test", "sender": .string(sender), "event_id": .string(id),
                "origin_server_ts": 1_793_005_300_000, "content": ["membership": .string(membership)], "unsigned": ["prev_content": ["membership": "join"]],
            ]
        }
        return [
            "next_batch": "s3",
            "rooms": [
                "leave": [
                    "!plain:fabric.test": ["timeline": ["events": [out("$alice-leaves-plain", "leave", "@alice:fabric.test")], "limited": false]],
                    "!secret:fabric.test": ["timeline": ["events": [out("$alice-banned-secret", "ban", "@bob:fabric.test")], "limited": false]],
                ]
            ],
        ]
    }

    /// An image message of Bob's with the event ID `id`.
    private static func image(_ id: String) -> JSONValue {
        [
            "type": "m.room.message", "sender": "@bob:fabric.test", "event_id": .string(id), "origin_server_ts": 1_793_005_260_000,
            "content": ["msgtype": "m.image", "body": "photo.png", "url": "mxc://fabric.test/photo"],
        ]
    }

    /// Quits the runtime and waits for its run and its tasks.
    func stop() async {
        await runtime.quit(.terminating)
        await running.value
        await host.settleAfterQuit()
    }

    /// The initial `/sync`: `!plain` ("Lobby", version 10) and `!secret` (version 11, encrypted) joined, `!invitedplain`
    /// and `!invitedsecret` (encrypted in its stripped state) invited.
    private static var initialSync: JSONValue {
        [
            "next_batch": "s1",
            "rooms": [
                "join": [
                    "!plain:fabric.test": joined("plain", version: "10", encrypted: false, name: "Lobby", alias: "#lobby:fabric.test"),
                    "!secret:fabric.test": joined("secret", version: "11", encrypted: true, alias: "#vault:fabric.test"),
                ],
                "invite": [
                    "!invitedplain:fabric.test": invited(encrypted: false),
                    "!invitedsecret:fabric.test": invited(encrypted: true),
                ],
            ],
        ]
    }

    /// A joined room's section: its creation, Alice's join, `m.room.name` when `name` is given, `m.room.canonical_alias`
    /// when `alias` is and, when `encrypted`, `m.room.encryption`.
    private static func joined(_ id: String, version: String, encrypted: Bool, name: String? = nil, alias: String? = nil) -> JSONValue {
        var events: [JSONValue] = [
            state("m.room.create", "", ["creator": "@bob:fabric.test", "room_version": .string(version)], id: "$create-\(id)"),
            state("m.room.member", "@alice:fabric.test", ["membership": "join"], id: "$alice-\(id)"),
        ]
        if let name {
            events.append(state("m.room.name", "", ["name": .string(name)], id: "$name-\(id)"))
        }
        if let alias {
            events.append(state("m.room.canonical_alias", "", ["alias": .string(alias)], id: "$alias-\(id)"))
        }
        if encrypted {
            events.append(state("m.room.encryption", "", ["algorithm": "m.megolm.v1.aes-sha2"], id: "$encryption-\(id)"))
        }
        return ["state": ["events": .array(events)], "timeline": ["events": [], "limited": false]]
    }

    /// An invitation's stripped state: the creation, Alice's invite and, when `encrypted`, `m.room.encryption`.
    private static func invited(encrypted: Bool) -> JSONValue {
        var events: [JSONValue] = [
            ["type": "m.room.create", "state_key": "", "sender": "@bob:fabric.test", "content": ["creator": "@bob:fabric.test", "room_version": "10"]],
            ["type": "m.room.member", "state_key": "@alice:fabric.test", "sender": "@bob:fabric.test", "content": ["membership": "invite"]],
        ]
        if encrypted {
            events.append(["type": "m.room.encryption", "state_key": "", "sender": "@bob:fabric.test", "content": ["algorithm": "m.megolm.v1.aes-sha2"]])
        }
        return ["invite_state": ["events": .array(events)]]
    }

    /// A state event of Bob's.
    private static func state(_ type: String, _ key: String, _ content: JSONValue, id: String) -> JSONValue {
        [
            "type": .string(type), "state_key": .string(key), "sender": "@bob:fabric.test", "event_id": .string(id),
            "origin_server_ts": 1_793_005_200_000, "content": content,
        ]
    }
}

extension ProcessAccountSourcesTests {
    /// A Read Only program's lookup of a person on another server (agent access 6.2, 4.10): Carol of `elsewhere.test` is
    /// only in the encrypted room, Dave of `elsewhere.test` in the unencrypted one. Under a grant without encrypted
    /// conversations Carol reads like a stranger, `other_server_not_allowed` with no request, while Dave is looked up;
    /// under a grant with them both are. Mistake caught: the reach decided from every shared room whatever the grant (a
    /// program learning, from the lookup being made, that Carol shares a hidden conversation with the user).
    @Test func otherServerLookupCountsOnlyTheConversationsTheGrantShows() async throws {
        // Arrange
        let world = try await SourcesWorld.start(named: "sources-reach")
        let carol = try UserId("@carol:elsewhere.test")
        let dave = try UserId("@dave:elsewhere.test")
        world.host.server.answerAlways(SourcesWorld.profiles, with: .response(.ok(["displayname": "Someone"])))
        try await world.sync(Self.joins([(carol, "!secret:fabric.test"), (dave, "!plain:fabric.test")]))
        let unencrypted = try world.grant(rooms: .unencryptedOnly)
        let every = try world.grant(rooms: .everyRoom)

        // Act
        let before = world.host.server.count(matching: SourcesWorld.profiles)
        let carolHidden = await Self.failure { () async throws(ToolError) in _ = try await world.sources.profile(of: carol, under: unencrypted) }
        let afterCarol = world.host.server.count(matching: SourcesWorld.profiles)
        let daveShown = try await world.sources.profile(of: dave, under: unencrypted)
        let carolShown = try await world.sources.profile(of: carol, under: every)
        let after = world.host.server.count(matching: SourcesWorld.profiles)
        await world.stop()

        // Assert
        #expect(carolHidden == .otherServerNotAllowed)
        #expect(afterCarol == before)
        #expect(daveShown == .found(UserText("Someone")))
        #expect(carolShown == .found(UserText("Someone")))
        #expect(after == before + 2)
    }

    /// A `/sync` in which each person joins their room.
    static func joins(_ people: [(UserId, String)]) -> JSONValue {
        var rooms = JSONObject()
        for (index, entry) in people.enumerated() {
            let join: JSONValue = [
                "type": "m.room.member", "state_key": .string(entry.0.rawValue), "sender": .string(entry.0.rawValue),
                "event_id": .string("$join-\(index)"), "origin_server_ts": 1_793_005_300_000, "content": ["membership": "join"],
            ]
            rooms[JSONKey(entry.1)] = ["timeline": ["events": [join], "limited": false]]
        }
        return ["next_batch": "s2", "rooms": ["join": .object(rooms)]]
    }
}
