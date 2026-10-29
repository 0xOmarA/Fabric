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

/// The identity features through the production composition (PLAN section 0, capability tests): an app process owning
/// a signed-in account (`ProcessRuntime`, whose `OwnerAssembly` builds the identity session and registers the room
/// administration kinds over it), reached as the window reaches it (`AccountIdentity` over `OwnerAccess` and the
/// account's command submitter), never built by the test. The homeserver gates `/sync`; the OpenID token, the
/// invitation and every identity request go to an identity server double (EI 1.37; identity-service-api.md; W12.2).
@Suite(.scratchDirectory)
struct IdentityCapabilityTests {
    /// Once the first sync delivers `m.identity_server`, a lookup through the owner turns alice's email address into her
    /// Matrix ID end to end (OpenID token, registration, the terms the user accepts, `/hash_details`, `/lookup`), and an
    /// unbound email address recorded through the window's submitter reaches the homeserver's `/invite` as a
    /// third-party invitation with the session's token.
    @Test func ownerCompositionLooksUpAnAddressAndInvitesByEmail() async throws {
        // Arrange
        let identity = IdentityServerDouble(time: ManualTimeSource())
        let owned = try await OwnedAccount.start { gated in IdentityRouting(homeserver: gated, identity: identity) }
        let alice = try ThreePidAddress(email: "alice@example.org")
        let carol = try ThreePidAddress(email: "carol@example.org")
        let room = try RoomId("!plans:fabric.test")
        identity.bind(alice, to: "@alice:example.org")
        identity.offer(#"{"terms":{"version":"1","en":{"name":"Terms","url":"https://id.example.org/terms"}}}"#, at: "https://id.example.org")
        await owned.server.requests(atLeast: 1, of: .sync)
        owned.server.releaseSync(
            #"{"next_batch":"s1","account_data":{"events":[{"type":"m.identity_server","content":{"base_url":"https://id.example.org"}}]},"rooms":{"join":{}}}"#)
        await owned.server.requests(atLeast: 2, of: .sync)
        let features = try await Self.features(of: owned)
        let presenter = RecordingTermsPresenter(.accept)

        // Act
        let found = try await features.lookup().lookUp([alice], interaction: .user(presenter), trace: TraceID.random())
        let invited = try await features.invitations().invite([carol], to: room, interaction: .none, trace: TraceID.random())
        await identity.requests(atLeast: 1, of: .inviteBy3PID)
        await owned.end()

        // Assert
        let invite = try #require(identity.requests.first { $0.operation == .inviteBy3PID })
        #expect(found.user(for: alice) == (try UserId("@alice:example.org")))
        #expect(presenter.asked.flatMap(\.policies).map(\.url) == ["https://id.example.org/terms"])
        #expect(
            identity.lines(at: "https://id.example.org").prefix(5) == [
                "POST /_matrix/identity/v2/account/register", "GET /_matrix/identity/v2/hash_details", "GET /_matrix/identity/v2/terms",
                "POST /_matrix/identity/v2/terms", "GET /_matrix/identity/v2/hash_details",
            ])
        #expect(identity.requests.first?.operation == .requestOpenIdToken)
        #expect(invited.map(\.outcome) == [.invitingByAddress])
        #expect(
            try Invite3pid(json: JSONDocument.parse(Array(invite.body.utf8)).root)
                == Invite3pid(idServer: "id.example.org", idAccessToken: IdentityAccessToken("id-token-1"), medium: "email", address: "carol@example.org"))
    }

    /// An email address validated at the identity server through the owner's session and bound with the window's
    /// `edge.threePid` command reaches the homeserver's `/account/3pid/bind` with the identity server's sid and the
    /// session's token, which the command never held.
    @Test func ownerCompositionValidatesAndBindsAnEmail() async throws {
        // Arrange
        let identity = IdentityServerDouble(time: ManualTimeSource())
        let owned = try await OwnedAccount.start { gated in IdentityRouting(homeserver: gated, identity: identity) }
        await owned.server.requests(atLeast: 1, of: .sync)
        owned.server.releaseSync(
            #"{"next_batch":"s1","account_data":{"events":[{"type":"m.identity_server","content":{"base_url":"https://id.example.org"}}]},"rooms":{"join":{}}}"#)
        await owned.server.requests(atLeast: 2, of: .sync)
        let features = try await Self.features(of: owned)
        let runtime = try #require(await owned.runtime.coordinator.runtime(of: owned.account.key))

        // Act
        let validation = try await features.validation()
        let opened = try await validation.requestEmail("alice@example.org", interaction: .none, trace: TraceID.random())
        let confirmed = try await validation.submit(IdentityServerDouble.validationCode, for: opened, interaction: .none, trace: TraceID.random())
        let command = try Command(ThreePidCommand(.bind(opened.binding)), lane: .serial(.accountSecurity), origin: .ui)
        _ = try await runtime.submitter.submit(command)
        await identity.requests(atLeast: 1, of: .bind3PID)
        await owned.end()

        // Assert
        let bind = try #require(identity.requests.first { $0.operation == .bind3PID })
        #expect(confirmed)
        #expect(
            try Bind3PIDRequest(json: JSONDocument.parse(Array(bind.body.utf8)).root)
                == Bind3PIDRequest(clientSecret: opened.contact.clientSecret, idServer: "id.example.org", idAccessToken: IdentityAccessToken("id-token-1"), sid: "is-sid-1"))
        #expect(!String(decoding: command.payload.encoded(), as: UTF8.self).contains("id-token"))
    }

    /// The window's identity features of `owned`'s account, as `AccountSurface` builds them over the owner and the
    /// account's submitter.
    private static func features(of owned: OwnedAccount) async throws -> AccountIdentity {
        let runtime = try #require(await owned.runtime.coordinator.runtime(of: owned.account.key))
        return AccountIdentity(
            owner: OwnerAccess(
                account: owned.account.key, coordinator: owned.runtime.coordinator, attention: owned.unit.environment.attention,
                time: owned.unit.environment.time, feed: ChangeFeed()),
            commands: runtime.submitter)
    }
}

/// The capability tests' wire: the OpenID token, invitations, the bind and every identity-server request go to the
/// identity double; everything else (sync, account data, keys) to the gated homeserver.
struct IdentityRouting: RequestSender {
    /// The account's homeserver.
    let homeserver: GatedHomeserver
    /// The identity servers, and the homeserver's identity-facing endpoints.
    let identity: IdentityServerDouble

    /// Sends `endpoint` to the server that answers it.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        if Self.goesToIdentity(E.operation, scope: scope) {
            return try await identity.send(endpoint, scope: scope, options: options)
        }
        return try await homeserver.send(endpoint, scope: scope, options: options)
    }

    /// Reads go through `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }

    /// Whether the identity double answers `operation` in `scope`.
    private static func goesToIdentity(_ operation: OperationID, scope: RequestScope) -> Bool {
        if case .identityServer = scope {
            return true
        }
        return [.requestOpenIdToken, .inviteBy3PID, .inviteUser, .bind3PID].contains(operation)
    }
}
