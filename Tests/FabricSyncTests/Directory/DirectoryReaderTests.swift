import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// The directory reader over a scripted homeserver (DC 9.9): what each read asks, which negative cache key and
/// remote dependency it carries, and how the answers become Fabric's values. The tuwunel counterparts of the
/// served files are in the integration suite; these tests pin the request shapes and the typed failures that
/// tuwunel does not exercise (the weaker oracle is the specification's own examples, which the scripted answers
/// follow).
struct DirectoryReaderTests {
    /// The device the reader sends for.
    private static let device = OwnDevice(user: AdminHarness.me, device: try! DeviceId("READERDEVICE"), account: try! AccountKey("00112233445566778899aabbccddeeff"))
    /// A server whose directory is read.
    private static let remote = try! ServerName("matrix.example.net")

    /// One directory chunk as a server writes it.
    private static let chunk = """
        {"room_id":"!swift:example.org","name":"Swift","topic":"All about Swift","canonical_alias":"#swift:example.org","num_joined_members":42,\
        "world_readable":true,"guest_can_join":false,"join_rule":"public","room_type":"m.space","avatar_url":"mxc://example.org/avatar"}
        """

    /// A listing without a search is a plain `GET` and a search is the filtered `POST` with the term in its filter;
    /// the page carries the rooms as Fabric's values and both tokens.
    @Test func plainListingUsesGetAndSearchUsesTheFilteredPost() async throws {
        // Arrange
        let server = AdminServer()
        let page = #"{"chunk":[\#(Self.chunk)],"next_batch":"n1","prev_batch":"p1","total_room_count_estimate":120}"#
        server.script(GetPublicRooms.self, always: .json(page))
        server.script(QueryPublicRooms.self, always: .json(page))
        let reader = DirectoryReader(device: Self.device, sender: server)

        // Act
        let listed = try await reader.publicRooms(PublicRoomsQuery(search: nil, server: nil, limit: 30, since: nil))
        let searched = try await reader.publicRooms(PublicRoomsQuery(search: "swift", server: nil, limit: 30, since: "n0"))

        // Assert
        #expect(server.count(of: GetPublicRooms.self) == 1)
        #expect(server.bodies(of: QueryPublicRooms.self) == [#"{"limit":30,"since":"n0","filter":{"generic_search_term":"swift"}}"#])
        #expect(listed == searched)
        let room = try #require(listed.rooms.first)
        #expect(room.id == AdminHarness.swiftRoom)
        #expect(room.name == UserText("Swift"))
        #expect(room.topic == UserText("All about Swift"))
        #expect(room.alias == (try RoomAlias("#swift:example.org")))
        #expect(room.joinedMembers == 42)
        #expect(room.worldReadable)
        #expect(!room.guestsCanJoin)
        #expect(room.joinRule == .public)
        #expect(room.roomType == "m.space")
        #expect(room.avatar == (try MxcUri("mxc://example.org/avatar")))
        #expect(listed.next == "n1")
        #expect(listed.previous == "p1")
        #expect(listed.estimatedTotal == 120)
    }

    /// Another server's directory is asked through the user's homeserver with that server's name as the remote
    /// dependency and its negative cache key, so a server that keeps failing is not asked again at once; the user's
    /// own directory has neither.
    @Test func anotherServersDirectoryCarriesItsNegativeCacheKeyAndDependency() async throws {
        // Arrange
        let server = AdminServer()
        server.script(GetPublicRooms.self, always: .json(#"{"chunk":[]}"#))
        let reader = DirectoryReader(device: Self.device, sender: server)

        // Act
        _ = try await reader.publicRooms(PublicRoomsQuery(search: nil, server: Self.remote, limit: 10, since: nil))
        _ = try await reader.publicRooms(PublicRoomsQuery(search: nil, server: nil, limit: 10, since: nil))
        let options = server.readOptions(of: GetPublicRooms.self)

        // Assert
        #expect(options.map(\.negativeCaching) == [.key(.publicRooms(Self.remote)), .off])
        #expect(options.map(\.base.dependency) == [.remoteServer(Self.remote), .homeserverOnly])
    }

    /// An alias resolves to its room and the servers that know it; the alias's own server is the remote dependency.
    @Test func aliasResolutionNamesTheRoomAndItsServers() async throws {
        // Arrange
        let server = AdminServer()
        server.script(GetRoomIdByAlias.self, always: .json(#"{"room_id":"!swift:example.org","servers":["example.org","other.net"]}"#))
        let reader = DirectoryReader(device: Self.device, sender: server)
        let alias = try RoomAlias("#swift:example.org")

        // Act
        let resolved = try await reader.resolve(alias)

        // Assert
        #expect(resolved == ResolvedAlias(room: AdminHarness.swiftRoom, servers: [try ServerName("example.org"), try ServerName("other.net")]))
        #expect(server.readOptions(of: GetRoomIdByAlias.self).map(\.base.dependency) == [.remoteServer(alias.server)])
    }

    /// An alias nobody holds is the server's `M_NOT_FOUND`, and a 2xx answer without a room is a protocol violation:
    /// neither becomes an empty resolution.
    @Test func unknownAliasAndRoomlessAnswerAreTypedFailures() async throws {
        // Arrange
        let missing = AdminServer()
        let roomless = AdminServer()
        roomless.script(GetRoomIdByAlias.self, always: .json("{}"))
        let alias = try RoomAlias("#nobody:example.org")

        // Act
        let notFound = await Self.failure { () async throws(NetworkFailure) in _ = try await DirectoryReader(device: Self.device, sender: missing).resolve(alias) }
        let violation = await Self.failure { () async throws(NetworkFailure) in _ = try await DirectoryReader(device: Self.device, sender: roomless).resolve(alias) }

        // Assert
        #expect(notFound == .rejected(.notFound, status: 404))
        guard case .protocolViolation? = violation else {
            Issue.record("a roomless answer was \(String(describing: violation))")
            return
        }
    }

    /// A room summary maps its fields and the user's own membership, asks with `via`, and is cached negatively under
    /// the target it was asked for.
    @Test func summaryMapsTheRoomAndCarriesItsNegativeCacheKey() async throws {
        // Arrange
        let server = AdminServer()
        server.script(
            GetRoomSummary.self,
            always: .json(
                """
                {"room_id":"!swift:example.org","name":"Swift","num_joined_members":7,"world_readable":false,"guest_can_join":true,\
                "join_rule":"restricted","allowed_room_ids":["!space:example.org"],"room_version":"11","membership":"invite"}
                """))
        server.script(GetVersions.self, always: .json(#"{"versions":["v1.15"]}"#))
        let reader = DirectoryReader(device: Self.device, sender: server)
        let target = RoomOrAlias.alias(try RoomAlias("#swift:matrix.example.net"))

        // Act
        let summary = try await reader.summary(of: target, via: [Self.remote])
        let options = try #require(server.readOptions(of: GetRoomSummary.self).first)

        // Assert
        #expect(summary.id == AdminHarness.swiftRoom)
        #expect(summary.guestsCanJoin)
        #expect(summary.joinRule == .restricted)
        #expect(summary.allowedRooms == [try RoomId("!space:example.org")])
        #expect(summary.roomVersion == "11")
        #expect(summary.membership == .invited)
        #expect(options.negativeCaching == .key(.roomSummary(target)))
        #expect(options.base.dependency == .remoteServer(try ServerName("matrix.example.net")))
    }

    /// The summary request follows the server's `/versions` (DESIGN 3.15's summary gate): the stable path from v1.15, MSC3266's
    /// unstable path on a server that lists only `im.nheko.summary` (its prefixed room version read too), and no request on a
    /// server that serves neither, which reads as the server's `M_UNRECOGNIZED`.
    @Test(arguments: [
        SummaryGateCase(versions: #"{"versions":["v1.15"]}"#, stable: 1, unstable: 0, served: true),
        SummaryGateCase(versions: #"{"versions":["v1.14"],"unstable_features":{"im.nheko.summary":true}}"#, stable: 0, unstable: 1, served: true),
        SummaryGateCase(versions: #"{"versions":["v1.16"],"unstable_features":{"im.nheko.summary":true}}"#, stable: 1, unstable: 0, served: true),
        SummaryGateCase(versions: #"{"versions":["v1.14"],"unstable_features":{"im.nheko.summary":false}}"#, stable: 0, unstable: 0, served: false),
        SummaryGateCase(versions: #"{"versions":["v1.14"]}"#, stable: 0, unstable: 0, served: false),
    ])
    func summaryRequestFollowsTheAdvertisedVersions(_ gate: SummaryGateCase) async throws {
        // Arrange
        let server = AdminServer()
        let answer = #"{"room_id":"!swift:example.org","num_joined_members":3,"world_readable":false,"guest_can_join":false,"im.nheko.summary.room_version":"10"}"#
        server.script(GetRoomSummary.self, always: .json(answer))
        server.script(GetRoomSummaryUnstable.self, always: .json(answer))
        server.script(GetVersions.self, always: .json(gate.versions))
        let reader = DirectoryReader(device: Self.device, sender: server)
        let target = RoomOrAlias.room(AdminHarness.swiftRoom)

        // Act
        let outcome: Result<RoomPreviewSummary, NetworkFailure>
        do throws(NetworkFailure) {
            outcome = .success(try await reader.summary(of: target, via: [Self.remote]))
        } catch {
            outcome = .failure(error)
        }

        // Assert
        #expect(server.count(of: GetRoomSummary.self) == gate.stable)
        #expect(server.count(of: GetRoomSummaryUnstable.self) == gate.unstable)
        switch outcome {
        case .success(let summary):
            #expect(gate.served)
            #expect(summary.roomVersion == (gate.unstable == 1 ? "10" : nil))
        case .failure(let failure):
            #expect(!gate.served)
            #expect(failure == .rejected(.unrecognized, status: 404))
        }
        #expect(server.readOptions(of: GetRoomSummaryUnstable.self).map(\.negativeCaching) == Array(repeating: .key(.roomSummary(target)), count: gate.unstable))
    }

    /// Versions the store recorded spare the `/versions` request; while the store knows none, the server is asked.
    @Test func recordedVersionsSpareTheVersionsRequest() async throws {
        // Arrange
        let server = AdminServer()
        server.script(GetRoomSummary.self, always: .json(#"{"room_id":"!swift:example.org","num_joined_members":3,"world_readable":false,"guest_can_join":false}"#))
        server.script(GetVersions.self, always: .json(#"{"versions":["v1.15"]}"#))
        let recorded = DirectoryReader(device: Self.device, sender: server, versions: .recorded(FixedVersions(.known(SupportedVersions(versions: ["v1.15"])))))
        let unknown = DirectoryReader(device: Self.device, sender: server, versions: .recorded(FixedVersions(.unknown(.notYetLoaded))))

        // Act
        _ = try await recorded.summary(of: .room(AdminHarness.swiftRoom), via: [])
        let askedAfterRecorded = server.count(of: GetVersions.self)
        _ = try await unknown.summary(of: .room(AdminHarness.swiftRoom), via: [])

        // Assert
        #expect(askedAfterRecorded == 0)
        #expect(server.count(of: GetVersions.self) == 1)
        #expect(server.count(of: GetRoomSummary.self) == 2)
    }

    /// A peek reads the room's `initialSync` when the server serves it, with the events and state of its answer.
    @Test func peekReadsInitialSyncWhenTheServerServesIt() async throws {
        // Arrange
        let server = AdminServer()
        server.script(
            RoomInitialSync.self,
            always: .json(
                """
                {"room_id":"!swift:example.org","membership":"leave","visibility":"public",\
                "messages":{"start":"s","end":"t7","chunk":[\(Self.message("$one"))]},"state":[\(Self.topic)]}
                """))
        let reader = DirectoryReader(device: Self.device, sender: server)

        // Act
        let peek = try await reader.peek(AdminHarness.swiftRoom)

        // Assert
        #expect(peek.events.map(Self.eventId) == [try EventId("$one")])
        #expect(peek.state.count == 1)
        #expect(peek.end == "t7")
        #expect(server.count(of: GetRoomEvents.self) == 0)
    }

    /// A server that does not serve `initialSync` (`M_UNRECOGNIZED`) is read through `/messages` and `/state`
    /// instead, oldest event first, and the peek then has no live token because history tokens page backwards.
    @Test func peekFallsBackToHistoryWhenInitialSyncIsUnrecognised() async throws {
        // Arrange
        let server = AdminServer()
        server.script(RoomInitialSync.self, always: .failure(.rejected(.unrecognized, status: 404)))
        server.script(GetRoomEvents.self, always: .json(#"{"start":"s","end":"e","chunk":[\#(Self.message("$newer")),\#(Self.message("$older"))]}"#))
        server.script(GetRoomState.self, always: .json("[\(Self.topic)]"))
        let reader = DirectoryReader(device: Self.device, sender: server)

        // Act
        let peek = try await reader.peek(AdminHarness.swiftRoom)

        // Assert
        #expect(peek.events.map(Self.eventId) == [try EventId("$older"), try EventId("$newer")])
        #expect(peek.state.count == 1)
        #expect(peek.end == nil)
    }

    /// A server that refuses a guest `initialSync` with `M_GUEST_ACCESS_FORBIDDEN` (tuwunel does, although the
    /// specification lists the endpoint among the guest ones) is read through `/messages` and `/state` too.
    @Test func peekFallsBackToHistoryWhenInitialSyncRefusesGuests() async throws {
        // Arrange
        let server = AdminServer()
        server.script(RoomInitialSync.self, always: .failure(.rejected(.guestAccessForbidden, status: 403)))
        server.script(GetRoomEvents.self, always: .json(#"{"start":"s","end":"e","chunk":[\#(Self.message("$only"))]}"#))
        server.script(GetRoomState.self, always: .json("[]"))
        let reader = DirectoryReader(device: Self.device, sender: server)

        // Act
        let peek = try await reader.peek(AdminHarness.swiftRoom)

        // Assert
        #expect(peek.events.map(Self.eventId) == [try EventId("$only")])
        #expect(server.count(of: RoomInitialSync.self) == 1)
    }

    /// Both reads are in flight before either is allowed to finish. Cancelling ends the whole preview.
    @Test func fallbackPreviewDoesNotQueueStateBehindMessages() async {
        // Arrange
        let server = AdminServer()
        server.script(RoomInitialSync.self, always: .failure(.rejected(.notFound, status: 404)))
        server.hangUnscripted()
        let time = ManualTimeSource()
        let reader = DirectoryReader(device: Self.device, sender: server)

        // Act
        let preview = time.activity.root("test.peek") {
            await Self.failure { () async throws(NetworkFailure) in _ = try await reader.peek(AdminHarness.swiftRoom) }
        }
        await time.activity.quiescent()
        let messages = server.count(of: GetRoomEvents.self)
        let state = server.count(of: GetRoomState.self)
        preview.cancel()
        let failure = await preview.value

        // Assert
        #expect(messages == 1)
        #expect(state == 1)
        #expect(failure == .cancelled)
    }

    /// A refusal ends the preview even when the other half never answers. No partial data is returned.
    @Test(arguments: [true, false]) func fallbackRefusalEndsBothReads(rejectState: Bool) async {
        // Arrange
        let server = AdminServer()
        let denied = NetworkFailure.rejected(.forbidden, status: 403)
        server.script(RoomInitialSync.self, always: .failure(.rejected(.unrecognized, status: 404)))
        server.script(GetRoomEvents.self, always: rejectState ? .hang : .failure(denied))
        server.script(GetRoomState.self, always: rejectState ? .failure(denied) : .hang)
        let time = ManualTimeSource()
        let reader = DirectoryReader(device: Self.device, sender: server)

        // Act
        let preview = time.activity.root("test.peek") {
            await Self.failure { () async throws(NetworkFailure) in _ = try await reader.peek(AdminHarness.swiftRoom) }
        }
        await time.activity.quiescent()
        preview.cancel()
        let failure = await preview.value

        // Assert
        #expect(failure == denied)
    }

    /// A room the user may not see is the server's `M_FORBIDDEN`; it is never answered with an empty peek.
    @Test func peekOfARoomTheUserMayNotSeeIsForbidden() async throws {
        // Arrange
        let server = AdminServer()
        server.script(RoomInitialSync.self, always: .failure(.rejected(.forbidden, status: 403)))
        let reader = DirectoryReader(device: Self.device, sender: server)

        // Act
        let failure = await Self.failure { () async throws(NetworkFailure) in _ = try await reader.peek(AdminHarness.swiftRoom) }

        // Assert
        #expect(failure == .rejected(.forbidden, status: 403))
        #expect(server.count(of: GetRoomEvents.self) == 0)
    }

    /// Following a peek asks `/events` for the room after the token, with the wait the caller chose.
    @Test func peekNextAsksForEventsAfterTheToken() async throws {
        // Arrange
        let server = AdminServer()
        server.script(PeekEvents.self) { request in
            request.from == "t7" && request.serverTimeout == .seconds(5) ? .json(#"{"start":"t7","end":"t9","chunk":[\#(Self.message("$live"))]}"#) : .failure(.cancelled)
        }
        let reader = DirectoryReader(device: Self.device, sender: server)

        // Act
        let peek = try await reader.peekNext(AdminHarness.swiftRoom, after: "t7", wait: .seconds(5))

        // Assert
        #expect(peek.events.map(Self.eventId) == [try EventId("$live")])
        #expect(peek.end == "t9")
    }

    /// The pushers list shows what other clients registered and keeps each push key, which its removal names, as an
    /// opaque handle that never prints, since it identifies a device.
    @Test func pusherSummaryNeverPrintsThePushkey() async throws {
        // Arrange
        let server = AdminServer()
        server.script(
            GetPushers.self,
            always: .json(
                """
                {"pushers":[{"pushkey":"secret-device-key","kind":"http","app_id":"org.example.app","app_display_name":"Example",\
                "device_display_name":"Omar's phone","lang":"en","data":{"url":"https://push.example.org/_matrix/push/v1/notify"}}]}
                """))
        let reader = DirectoryReader(device: Self.device, sender: server)

        // Act
        let pushers = try await reader.pushers()

        // Assert
        #expect(
            pushers == [
                PusherSummary(
                    identity: PusherIdentity(appId: "org.example.app", pushkey: PusherKey("secret-device-key")), kind: "http",
                    appName: UserText("Example"), deviceName: UserText("Omar's phone"), language: "en")
            ])
        #expect(pushers.first?.identity.pushkey.revealForRequest() == "secret-device-key")
        #expect(!String(reflecting: pushers).contains("secret-d"))
        #expect(!"\(pushers)".contains("secret-device-key"))
    }

    /// The support document lists administrators and security contacts and the support page.
    @Test func supportContactsMapRolesAndPage() async throws {
        // Arrange
        let server = AdminServer()
        server.script(
            GetWellknownSupport.self,
            always: .json(
                """
                {"contacts":[{"matrix_id":"@admin:example.org","email_address":"admin@example.org","role":"m.role.admin"},\
                {"email_address":"security@example.org","role":"m.role.security"},{"matrix_id":"@press:example.org","role":"org.example.press"}],\
                "support_page":"https://example.org/support"}
                """))
        let reader = DirectoryReader(device: Self.device, sender: server)

        // Act
        let support = try await reader.supportContacts()

        // Assert
        #expect(support.page == "https://example.org/support")
        #expect(
            support.contacts == [
                SupportContact(role: .administrator, user: try UserId("@admin:example.org"), email: "admin@example.org"),
                SupportContact(role: .security, user: nil, email: "security@example.org"),
                SupportContact(role: .other("org.example.press"), user: try UserId("@press:example.org"), email: nil),
            ])
        #expect(server.scopes(of: GetWellknownSupport.self) == [.anonymous(try HomeserverURL(validating: "https://example.org"))])
    }

    /// The support document is asked of the hostname of the user's server name (`support.yaml`: "the hostname of the
    /// homeserver's server name"), under the anonymous scope of that host: never the account's scope, whose base URL
    /// a delegated server (`matrix.org` served from `https://matrix-client.matrix.org/prefix`) puts on another host
    /// and under a path prefix, and whose token must not travel to the server name's host. The URL on the wire is
    /// checked over the real coordinator by `SupportContactsCompositionTests`.
    @Test func supportIsReadFromTheServerNameHostNotTheBaseURL() async throws {
        // Arrange
        let server = AdminServer()
        server.script(GetWellknownSupport.self, always: .json("{\"support_page\":\"https://matrix.org/support\"}"))
        let device = OwnDevice(user: try UserId("@a:matrix.org"), device: try DeviceId("READERDEVICE"), account: try AccountKey("00112233445566778899aabbccddeeff"))

        // Act
        let support = try await DirectoryReader(device: device, sender: server).supportContacts()

        // Assert
        #expect(support == ServerSupport(contacts: [], page: "https://matrix.org/support"))
        #expect(server.scopes(of: GetWellknownSupport.self) == [.anonymous(try HomeserverURL(validating: "https://matrix.org"))])
    }

    /// A server name with a port is asked on its hostname alone, as the spec's `https://hostname/.well-known/...`
    /// says: the port is usually the federation port.
    @Test func supportDropsTheServerNamePort() async throws {
        // Arrange
        let server = AdminServer()
        server.script(GetWellknownSupport.self, always: .json("{\"support_page\":\"https://example.org/support\"}"))
        let device = OwnDevice(
            user: try UserId("@a:example.org:8448"), device: try DeviceId("READERDEVICE"), account: try AccountKey("00112233445566778899aabbccddeeff"))

        // Act
        _ = try await DirectoryReader(device: device, sender: server).supportContacts()

        // Assert
        #expect(server.scopes(of: GetWellknownSupport.self) == [.anonymous(try HomeserverURL(validating: "https://example.org"))])
    }

    /// Third-party networks are listed by protocol ID in order, and a location query sends its fields as a map.
    @Test func thirdPartyNetworksAreSortedAndLocationFieldsTravelAsAMap() async throws {
        // Arrange
        let protocolBody = #"{"user_fields":["nick"],"location_fields":["channel"],"field_types":{},"instances":[]}"#
        let server = AdminServer()
        server.script(GetProtocols.self, always: .json(#"{"slack":\#(protocolBody),"irc":\#(protocolBody)}"#))
        server.script(
            QueryLocationByProtocol.self, always: .json(##"[{"alias":"#irc_swift:example.org","protocol":"irc","fields":{"channel":"#swift"}}]"##))
        let reader = DirectoryReader(device: Self.device, sender: server)

        // Act
        let networks = try await reader.thirdPartyNetworks()
        let locations = try await reader.thirdPartyLocations(in: "irc", matching: ["channel": "#swift"])

        // Assert
        #expect(networks.map(\.id) == ["irc", "slack"])
        #expect(locations.map(\.alias) == ["#irc_swift:example.org"])
        #expect(locations.first?.`protocol` == "irc")
    }

    /// The reverse lookups by third-party alias and by third-party user ID send the identifier as the query and decode
    /// every entry the server lists, with its fields (the specification's examples; tuwunel answers both with empty
    /// lists, so this is the oracle for their non-empty answers).
    @Test func thirdPartyReverseLookupsDecodeEveryListedEntry() async throws {
        // Arrange
        let server = AdminServer()
        server.script(QueryLocationByAlias.self) { request in
            request.alias == "#freenode_#matrix:matrix.org"
                ? .json(##"[{"alias":"#freenode_#matrix:matrix.org","protocol":"irc","fields":{"network":"freenode","channel":"#matrix"}}]"##)
                : .failure(.cancelled)
        }
        server.script(QueryUserByID.self) { request in
            request.userid == "@_gitter_jim:matrix.org"
                ? .json(##"[{"userid":"@_gitter_jim:matrix.org","protocol":"gitter","fields":{"user":"jim"}}]"##) : .failure(.cancelled)
        }
        let reader = DirectoryReader(device: Self.device, sender: server)

        // Act
        let locations = try await reader.thirdPartyLocations(forAlias: "#freenode_#matrix:matrix.org")
        let users = try await reader.thirdPartyUsers(forUserId: "@_gitter_jim:matrix.org")

        // Assert
        #expect(locations.map(\.alias) == ["#freenode_#matrix:matrix.org"])
        #expect(locations.map(\.`protocol`) == ["irc"])
        #expect(locations.first?.fields["channel"] == .string("#matrix"))
        #expect(users.map(\.userid) == ["@_gitter_jim:matrix.org"])
        #expect(users.first?.fields["user"] == .string("jim"))
    }

    /// An OpenID token request is addressed to the account's own user, and the answer is the token with its lifetime.
    @Test func openIdTokenRequestIsAddressedToTheAccountsUser() async throws {
        // Arrange
        let server = AdminServer()
        let asked = AskedUsers()
        server.script(RequestOpenIdToken.self) { request in
            asked.record(request.userId)
            return .json(#"{"access_token":"openid-token","token_type":"Bearer","matrix_server_name":"example.org","expires_in":3600}"#)
        }
        let reader = DirectoryReader(device: Self.device, sender: server)

        // Act
        let token = try await reader.requestOpenIdToken()

        // Assert
        #expect(asked.users == [AdminHarness.me])
        #expect(token.expiresIn == 3600)
        #expect(token.matrixServerName == "example.org")
    }

    /// A stored filter is named by the ID the server gives, and the same ID reads it back.
    @Test func definedFilterIsReadBackByItsId() async throws {
        // Arrange
        let server = AdminServer()
        server.script(DefineFilter.self, always: .json(#"{"filter_id":"filter-7"}"#))
        server.script(GetFilter.self) { request in request.filterId.rawValue == "filter-7" ? .json(#"{"room":{"timeline":{"limit":5}}}"#) : .failure(.cancelled) }
        let reader = DirectoryReader(device: Self.device, sender: server)

        // Act
        let identifier = try await reader.defineFilter(DefineFilterRequest())
        let filter = try await reader.filter(identifier)

        // Assert
        #expect(identifier.rawValue == "filter-7")
        #expect(filter.room != nil)
    }

    /// A policy server is looked up at the typed name over `https` under the anonymous scope of that server, and
    /// designating it writes `m.room.policy` with the name and the key it published.
    @Test func policyServerLookupAndDesignationCarryNameAndKey() async throws {
        // Arrange
        let server = AdminServer()
        server.script(GetWellknownPolicy.self, always: .json(#"{"public_keys":{"ed25519":"base64key"}}"#))
        let policy = try ServerName("policy.example.net")

        // Act
        let offer = try await PolicyServerDiscovery.lookup(policy, sender: server)
        let command = try PolicyServerDiscovery.designation(of: offer, in: AdminHarness.room)

        // Assert
        #expect(offer == PolicyServerOffer(server: policy, ed25519Key: "base64key"))
        #expect(server.scopes(of: GetWellknownPolicy.self) == [.anonymous(try HomeserverURL(validating: "https://policy.example.net"))])
        #expect(command.eventType.rawValue == "m.room.policy")
        #expect(command.stateKey.rawValue.isEmpty)
        #expect(command.content == JSONObject(members: [
            JSONObject.Member(key: "via", value: "policy.example.net"),
            JSONObject.Member(key: "public_keys", value: ["ed25519": "base64key"]),
        ]))
    }

    /// A policy server named with a port is looked up on its hostname alone (`policy_server.yaml`:
    /// `https://hostname/.well-known/matrix/policy_server`), while the designation keeps the name the user typed.
    @Test func policyServerLookupDropsTheServerNamePort() async throws {
        // Arrange
        let server = AdminServer()
        server.script(GetWellknownPolicy.self, always: .json(#"{"public_keys":{"ed25519":"base64key"}}"#))
        let policy = try ServerName("policy.example.net:8448")

        // Act
        let offer = try await PolicyServerDiscovery.lookup(policy, sender: server)

        // Assert
        #expect(offer == PolicyServerOffer(server: policy, ed25519Key: "base64key"))
        #expect(server.scopes(of: GetWellknownPolicy.self) == [.anonymous(try HomeserverURL(validating: "https://policy.example.net"))])
    }

    /// A server that publishes no policy server answers 404, which stays the server's `M_NOT_FOUND`.
    @Test func serverWithoutPolicyServerAnswersNotFound() async throws {
        // Arrange
        let server = AdminServer()

        // Act
        let failure = await Self.failure { () async throws(NetworkFailure) in _ = try await PolicyServerDiscovery.lookup(Self.remote, sender: server) }

        // Assert
        #expect(failure == .rejected(.notFound, status: 404))
    }
}

/// Shared pieces of the reader tests.
extension DirectoryReaderTests {
    /// An event JSON of a message, as `/messages` and `initialSync` carry it.
    static func message(_ id: String) -> String {
        """
        {"event_id":"\(id)","type":"m.room.message","sender":"@a:example.org","origin_server_ts":1,"room_id":"!swift:example.org",\
        "content":{"msgtype":"m.text","body":"hi"}}
        """
    }

    /// A topic state event JSON.
    static let topic = """
        {"event_id":"$topic","type":"m.room.topic","state_key":"","sender":"@a:example.org","origin_server_ts":1,"room_id":"!swift:example.org",\
        "content":{"topic":"Swift"}}
        """

    /// The ID of a received event; the tests only ship valid ones.
    static func eventId(_ received: ReceivedEvent) -> EventId? {
        guard case .valid(let event, _) = received.event else {
            return nil
        }
        return event.eventId
    }

    /// The failure `operation` ends with, `nil` when it succeeds.
    static func failure(_ operation: () async throws(NetworkFailure) -> Void) async -> NetworkFailure? {
        do {
            try await operation()
            return nil
        } catch {
            return error
        }
    }
}

/// What a scripted handler saw, shared with the test.
final class AskedUsers: Sendable {
    /// The users and kinds seen.
    private let seen = Mutex(AskedState())

    /// The users the requests named.
    var users: [UserId] {
        seen.withLock { $0.users }
    }

    /// The registration kinds the requests carried.
    var registerKinds: [RegisterKind] {
        seen.withLock { $0.kinds }
    }

    /// Notes a user.
    func record(_ user: UserId) {
        seen.withLock { $0.users.append(user) }
    }

    /// Notes a registration kind.
    func recordKind(_ kind: RegisterKind?) {
        if let kind {
            seen.withLock { $0.kinds.append(kind) }
        }
    }
}

/// The users and kinds a handler saw.
private struct AskedState: Sendable {
    /// Users.
    var users: [UserId] = []
    /// Kinds.
    var kinds: [RegisterKind] = []
}

/// One server's `/versions` answer and the summary requests it should get.
struct SummaryGateCase: Sendable, CustomTestStringConvertible {
    /// The `/versions` body.
    let versions: String
    /// Requests to the stable path.
    let stable: Int
    /// Requests to the unstable path.
    let unstable: Int
    /// Whether a summary is had at all.
    let served: Bool

    /// The versions, as the argument label.
    var testDescription: String { versions }
}

/// Versions a store recorded, fixed for a test.
struct FixedVersions: SupportedVersionsReading {
    /// What the store holds.
    let versions: Knowledge<SupportedVersions>

    /// A source answering `versions`.
    init(_ versions: Knowledge<SupportedVersions>) {
        self.versions = versions
    }

    /// The fixed answer.
    func supportedVersions() async -> Knowledge<SupportedVersions> {
        versions
    }
}
