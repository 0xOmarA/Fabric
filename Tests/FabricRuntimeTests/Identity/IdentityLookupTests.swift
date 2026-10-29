import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// Hashed lookups and invitations by address over the production identity session, lookup and room kinds, with an
/// identity server double (identity-service-api.md "Association lookup"; third_party_invites.md; EI 1.37, DC 12.1).
@Suite(.scratchDirectory)
struct IdentityLookupTests {
    /// The lookup reads `/hash_details` first and sends its pepper with SHA-256 queries; the user each query is bound to
    /// comes back under the address the caller gave, and an unbound address has none.
    @Test func lookupSendsThePepperFromHashDetails() async throws {
        // Arrange
        let unit = try await IdentitySessionUnit.make()
        try await unit.setGlobal("m.identity_server", content: "{\"base_url\":\"https://id.example.org\"}")
        let alice = try ThreePidAddress(email: "Alice@Example.com")
        let carol = try ThreePidAddress(email: "carol@example.com")
        unit.server.bind(alice, to: "@alice:example.com")
        unit.server.hash(["none", "sha256"], peppers: ["pepper-1"])

        // Act
        let found = try await IdentityLookup(session: unit.session).lookUp([alice, carol], interaction: .none, trace: TraceID.random())

        // Assert
        let request = try #require(unit.server.requests.first { $0.operation == .identityLookupUsersV2 })
        let body = try IdentityLookupUsersV2Request(json: try JSONDocument.parse(Array(request.body.utf8)).root)
        #expect(body.algorithm == "sha256")
        #expect(body.pepper == "pepper-1")
        #expect(Set(body.addresses) == [IdentityLookupHashing.sha256(alice, pepper: "pepper-1"), IdentityLookupHashing.sha256(carol, pepper: "pepper-1")])
        #expect(found.user(for: alice) == (try UserId("@alice:example.com")))
        #expect(found.user(for: carol) == nil)
        #expect(unit.server.lines(at: "https://id.example.org").suffix(2) == ["GET /_matrix/identity/v2/hash_details", "POST /_matrix/identity/v2/lookup"])
    }

    /// A server offering only `none` gets no lookup until the user agreed for it: the lookup says so and sends nothing;
    /// once the consent is recorded, the addresses go in clear text with the pepper.
    @Test func noneOnlyLookupWarnsAndWaitsForTheStoredConsent() async throws {
        // Arrange
        let unit = try await IdentitySessionUnit.make()
        try await unit.setGlobal("m.identity_server", content: "{\"base_url\":\"https://id.example.org\"}")
        let server = try IdentityServerURL(validating: "https://id.example.org")
        let alice = try ThreePidAddress(email: "alice@example.com")
        unit.server.bind(alice, to: "@alice:example.com")
        unit.server.hash(["none"])
        let lookup = IdentityLookup(session: unit.session)

        // Act
        let refused = await Self.failure { () async throws(IdentityLookupFailure) in
            _ = try await lookup.lookUp([alice], interaction: .none, trace: TraceID.random())
        }
        let lookupsBeforeConsent = unit.server.requests.filter { $0.operation == .identityLookupUsersV2 }.count
        let consentBefore = try await unit.session.unhashedConsent(at: server)
        try await unit.session.recordUnhashedConsent(at: server)
        let found = try await lookup.lookUp([alice], interaction: .none, trace: TraceID.random())

        // Assert
        let request = try #require(unit.server.requests.first { $0.operation == .identityLookupUsersV2 })
        let body = try IdentityLookupUsersV2Request(json: try JSONDocument.parse(Array(request.body.utf8)).root)
        #expect(refused == .unhashedNeedsConsent(server))
        #expect(lookupsBeforeConsent == 0)
        #expect(consentBefore == .notGiven)
        #expect(body.algorithm == "none")
        #expect(body.addresses == ["alice@example.com email"])
        #expect(body.pepper == "matrixrocks")
        #expect(found.user(for: alice) == (try UserId("@alice:example.com")))
    }

    /// A lookup refused with `M_INVALID_PEPPER` (the server rotated it) reads `/hash_details` once more and repeats with
    /// the new pepper; a second refusal ends the lookup instead of looping.
    @Test func invalidPepperRereadsHashDetailsOnce() async throws {
        // Arrange
        let unit = try await IdentitySessionUnit.make()
        try await unit.setGlobal("m.identity_server", content: "{\"base_url\":\"https://id.example.org\"}")
        let alice = try ThreePidAddress(email: "alice@example.com")
        unit.server.bind(alice, to: "@alice:example.com")
        let lookup = IdentityLookup(session: unit.session)
        unit.server.hash(["sha256"], peppers: ["old", "new"])

        // Act
        unit.server.fail(.identityLookupUsersV2, with: .rejected(.invalidPepper, status: 400))
        let repeated = try await lookup.lookUp([alice], interaction: .none, trace: TraceID.random())
        unit.server.fail(.identityLookupUsersV2, with: .rejected(.invalidPepper, status: 400), times: 2)
        let looping = await Self.failure { () async throws(IdentityLookupFailure) in
            _ = try await lookup.lookUp([alice], interaction: .none, trace: TraceID.random())
        }

        // Assert
        let operations = unit.server.requests.filter { $0.server == "https://id.example.org" }.map(\.operation).filter { $0 != .identityRegisterAccount }
        #expect(repeated.user(for: alice) == (try UserId("@alice:example.com")))
        #expect(looping == .identity(.network(.rejected(.invalidPepper, status: 400))))
        #expect(
            operations == [
                .identityGetHashDetails, .identityLookupUsersV2, .identityGetHashDetails, .identityLookupUsersV2, .identityGetHashDetails,
                .identityLookupUsersV2, .identityGetHashDetails, .identityLookupUsersV2,
            ])
    }

    /// A passive lookup (Settings' find-me boxes) uses only a token Fabric already holds: with none it sends nothing at
    /// all, not even the OpenID request; with one it looks up; when the server has dropped that token, or asks for
    /// terms, it ends with the reason and neither registers again nor posts terms.
    @Test func passiveLookupUsesOnlyAHeldTokenAndAsksNothing() async throws {
        // Arrange
        let unit = try await IdentitySessionUnit.make()
        try await unit.setGlobal("m.identity_server", content: "{\"base_url\":\"https://id.example.org\"}")
        let alice = try ThreePidAddress(email: "alice@example.com")
        unit.server.bind(alice, to: "@alice:example.com")
        let lookup = IdentityLookup(session: unit.session)

        // Act
        let unregistered = await Self.failure { () async throws(IdentityLookupFailure) in
            _ = try await lookup.lookUp([alice], interaction: .passive, trace: TraceID.random())
        }
        let requestsBeforeRegistration = unit.server.requests.count
        _ = try await unit.session.credentials(interaction: .none, trace: TraceID.random())
        let found = try await lookup.lookUp([alice], interaction: .passive, trace: TraceID.random())
        unit.server.offer("{\"terms\":{\"version\":\"1\",\"en\":{\"name\":\"Terms\",\"url\":\"https://id.example.org/terms\"}}}", at: "https://id.example.org")
        let termsMissing = await Self.failure { () async throws(IdentityLookupFailure) in
            _ = try await lookup.lookUp([alice], interaction: .passive, trace: TraceID.random())
        }
        unit.server.forgetTokens(at: "https://id.example.org")
        let dropped = await Self.failure { () async throws(IdentityLookupFailure) in
            _ = try await IdentityLookup(session: unit.restarted().session).lookUp([alice], interaction: .passive, trace: TraceID.random())
        }

        // Assert
        let server = try IdentityServerURL(validating: "https://id.example.org")
        let operations = unit.server.requests.map(\.operation)
        #expect(unregistered == .identity(.notRegistered))
        #expect(requestsBeforeRegistration == 0)
        #expect(found.user(for: alice) == (try UserId("@alice:example.com")))
        #expect(
            termsMissing
                == .identity(
                    .termsRequired(
                        IdentityTermsRequest(
                            server: server,
                            policies: [IdentityTermsPolicy(id: "terms", version: "1", name: UserText("Terms"), url: "https://id.example.org/terms", language: "en")]))))
        #expect(dropped == .identity(.notRegistered))
        #expect(operations.count { $0 == .identityRegisterAccount } == 1)
        #expect(operations.count { $0 == .requestOpenIdToken } == 1)
        #expect(!operations.contains(.identityAgreeToTerms))
    }

    /// An address bound to a Matrix user invites that user on the room's lane, never by address; an unbound email address
    /// becomes a third-party invitation naming the server it was looked up at, whose command holds no token; an unbound
    /// phone number cannot be invited.
    @Test func boundAddressInvitesTheMatrixUserNotThe3pid() async throws {
        // Arrange
        let unit = try await IdentitySessionUnit.make()
        try await unit.setGlobal("m.identity_server", content: "{\"base_url\":\"https://id.example.org\"}")
        let room = try RoomId("!room:fabric.test")
        let bound = try ThreePidAddress(email: "alice@example.com")
        let unbound = try ThreePidAddress(email: "carol@example.com")
        let phone = try ThreePidAddress(phone: "+447700900000")
        unit.server.bind(bound, to: "@alice:example.com")
        let commands = RecordingCommands()

        // Act
        let results = try await AddressInvitations(lookup: IdentityLookup(session: unit.session), commands: commands)
            .invite([bound, unbound, phone], to: room, interaction: .none, trace: TraceID.random())

        // Assert
        let alice = try UserId("@alice:example.com")
        #expect(commands.commands.map(\.kind) == [MembershipCommand.kind, RoomAdminCommand.kind])
        #expect(
            results.map(\.outcome) == [
                .invitingUser(alice, CommandReceipt(id: commands.commands[0].id, placement: .alreadyPresent)),
                .invitingByAddress(CommandReceipt(id: commands.commands[1].id, placement: .alreadyPresent)),
                .notInvitable(.phoneNumberWithoutAccount),
            ])
        #expect(commands.commands.first?.lane == .serial(.room(room)))
        #expect(try MembershipCommand(json: Self.view(commands.commands[0].payload)) == MembershipCommand(room: room, action: .invite(alice)))
        #expect(
            try RoomAdminCommand(json: Self.view(commands.commands[1].payload)).action
                == .inviteByThirdParty(room, ThirdPartyInvitee(identityServer: try IdentityServerURL(validating: "https://id.example.org"), address: unbound)))
        #expect(!String(decoding: commands.commands[1].payload.encoded(), as: UTF8.self).contains("id-token"))
    }

    /// A new room with addresses is one creation command: the bound address joins the request's `invite` as its Matrix
    /// user, the unbound email address goes to `thirdParty` (never a token), the unbound phone number is not invited,
    /// and each invited address names the creation's receipt.
    @Test func createRoomInvitesBoundAddressesAsUsersAndTheRestByEmail() async throws {
        // Arrange
        let unit = try await IdentitySessionUnit.make()
        try await unit.setGlobal("m.identity_server", content: "{\"base_url\":\"https://id.example.org\"}")
        let bound = try ThreePidAddress(email: "alice@example.com")
        let unbound = try ThreePidAddress(email: "carol@example.com")
        let phone = try ThreePidAddress(phone: "+447700900000")
        unit.server.bind(bound, to: "@alice:example.com")
        let commands = RecordingCommands()

        // Act
        let creation = try await AddressInvitations(lookup: IdentityLookup(session: unit.session), commands: commands)
            .createRoom(CreateRoomRequest(name: "Planning"), inviting: [bound, unbound, phone], interaction: .none, trace: TraceID.random())

        // Assert
        let command = try #require(commands.commands.first)
        let payload = try CreateRoomCommand(json: Self.view(command.payload))
        let receipt = CommandReceipt(id: command.id, placement: .alreadyPresent)
        #expect(commands.commands.map(\.kind) == [CreateRoomCommand.kind])
        #expect(payload.request.invite == [try UserId("@alice:example.com")])
        #expect(payload.request.invite3pid == nil)
        #expect(payload.thirdParty == [ThirdPartyInvitee(identityServer: try IdentityServerURL(validating: "https://id.example.org"), address: unbound)])
        #expect(creation.recorded == .recorded(receipt))
        #expect(
            creation.invitations.map(\.outcome) == [
                .invitingUser(try UserId("@alice:example.com"), receipt), .invitingByAddress(receipt), .notInvitable(.phoneNumberWithoutAccount),
            ])
        #expect(!String(decoding: command.payload.encoded(), as: UTF8.self).contains("id-token"))
    }

    /// The third-party invitation's request carries all four required members: the identity server's name, the
    /// session's token, the medium and the address.
    @Test func unboundAddressSendsInvite3pidWithServerAndToken() async throws {
        // Arrange
        let unit = try await IdentitySessionUnit.make()
        try await unit.setGlobal("m.identity_server", content: "{\"base_url\":\"https://id.example.org\"}")
        let room = try RoomId("!room:fabric.test")
        let invitee = ThirdPartyInvitee(identityServer: try IdentityServerURL(validating: "https://id.example.org"), address: try ThreePidAddress(email: "carol@example.com"))
        let kinds = try Self.adminKinds(unit, identity: .session(unit.session))

        // Act
        try await unit.run(Self.adminIntent(.inviteByThirdParty(room, invitee)), kinds: kinds)

        // Assert
        let invite = try #require(unit.server.requests.first { $0.operation == .inviteBy3PID })
        let body = try Invite3pid(json: try JSONDocument.parse(Array(invite.body.utf8)).root)
        #expect(invite.line == "POST /_matrix/client/v3/rooms/%21room%3Afabric.test/invite")
        #expect(body == Invite3pid(idServer: "id.example.org", idAccessToken: IdentityAccessToken("id-token-1"), medium: "email", address: "carol@example.com"))
    }

    /// With the identity server turned off, an email invitation ends with the refusal's code and nothing reaches the
    /// homeserver's `/invite`.
    @Test func disabledIdentityServerRefusesEmailInviteWithoutSending() async throws {
        // Arrange
        let unit = try await IdentitySessionUnit.make()
        try await unit.setGlobal("m.identity_server", content: #"{"base_url":null}"#)
        let room = try RoomId("!room:fabric.test")
        let invitee = ThirdPartyInvitee(identityServer: try IdentityServerURL(validating: "https://id.example.org"), address: try ThreePidAddress(email: "carol@example.com"))
        let kinds = try Self.adminKinds(unit, identity: .session(unit.session))
        let intent = Self.adminIntent(.inviteByThirdParty(room, invitee))

        // Act
        try await unit.run(intent, kinds: kinds)
        let reason = try await unit.terminalReason(of: intent.id)

        // Assert
        #expect(reason == .rejected(try ErrorCode(IdentityRefusal.identityServerOff)))
        #expect(unit.server.requests.isEmpty)
    }

    /// Creating a room with an email address sends `invite_3pid` with the session's credentials when the request is made,
    /// and the stored creation holds the address only, never the token.
    @Test func createRoomWithAnEmailAddressCarriesInvite3pid() async throws {
        // Arrange
        let unit = try await IdentitySessionUnit.make()
        try await unit.setGlobal("m.identity_server", content: "{\"base_url\":\"https://id.example.org\"}")
        let invitee = ThirdPartyInvitee(identityServer: try IdentityServerURL(validating: "https://id.example.org"), address: try ThreePidAddress(email: "carol@example.com"))
        var kinds = IntentKindRegistry()
        try kinds.register(CreateRoomKind(device: IdentitySessionUnit.own, sender: unit.server, kinds: IntentKindRegistry(), identity: .session(unit.session)))
        let payload = RoomCreationPayload(request: CreateRoomRequest(name: "Planning"), thirdParty: [invitee], purpose: .room)
        let id = IntentID.random()

        // Act
        try await unit.run(
            NewIntent<CreateRoomKind>(
                id: id, payload: payload, key: IdempotencyKey(kind: CreateRoomKind.id, natural: id.bytes), source: .command(.ui), dependencies: [],
                trace: TraceID.random()),
            kinds: kinds)

        // Assert
        let create = try #require(unit.server.requests.first { $0.operation == .createRoom })
        let body = try CreateRoomRequest(json: try JSONDocument.parse(Array(create.body.utf8)).root)
        #expect(body.invite3pid == [Invite3pid(idServer: "id.example.org", idAccessToken: IdentityAccessToken("id-token-1"), medium: "email", address: "carol@example.com")])
        #expect(body.name == "Planning")
        #expect(payload.request.invite3pid == nil)
        #expect(!String(decoding: payload.jsonValue().encoded(), as: UTF8.self).contains("id-token"))
    }

    /// The room-administration kinds of the owner over the unit's store, with `identity` as their identity session.
    private static func adminKinds(_ unit: IdentitySessionUnit, identity: IdentityReach) throws -> IntentKindRegistry {
        var kinds = IntentKindRegistry()
        try RoomAdminPipeline(
            context: RoomAdminContext(
                device: IdentitySessionUnit.own, sender: unit.server, readers: unit.readers, feed: unit.feed, time: unit.time.timeSource, identity: identity)
        ).register(into: &kinds)
        return kinds
    }

    /// A `sync.roomAdmin` intent of `action`.
    private static func adminIntent(_ action: RoomAdminAction) -> NewIntent<RoomAdminKind> {
        let id = IntentID.random()
        return NewIntent<RoomAdminKind>(
            id: id, payload: RoomAdminPayload(command: RoomAdminCommand(action), stage: .requested), key: IdempotencyKey(kind: RoomAdminKind.id, natural: id.bytes),
            source: .command(.ui), dependencies: [], trace: TraceID.random())
    }

    /// The view of `value`.
    private static func view(_ value: JSONValue) throws -> JSONView {
        try JSONDocument.parse(value.encoded()).root
    }

    /// The failure `body` throws, or `nil`.
    private static func failure(_ body: () async throws(IdentityLookupFailure) -> Void) async -> IdentityLookupFailure? {
        do {
            try await body()
            return nil
        } catch {
            return error
        }
    }
}
