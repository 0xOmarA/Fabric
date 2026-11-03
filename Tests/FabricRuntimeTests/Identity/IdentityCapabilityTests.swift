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
    /// unbound email address recorded through the window's submitter reaches the homeserver's `/invite` once, as a
    /// third-party invitation with the session's token, and its intent succeeds. The test waits for the intent's end,
    /// not for the request: the request comes before the end, so both are read once the intent ended.
    @Test func ownerCompositionLooksUpAnAddressAndInvitesByEmail() async throws {
        // Arrange
        let identity = IdentityServerDouble(time: ManualTimeSource())
        let owned = try await OwnedAccount.start { gated in IdentityRouting(homeserver: gated, identity: identity) }
        let alice = try ThreePidAddress(email: "alice@example.org")
        let carol = try ThreePidAddress(email: "carol@example.org")
        let room = try RoomId("!plans:fabric.test")
        identity.bind(alice, to: "@alice:example.org")
        identity.offer("{\"terms\":{\"version\":\"1\",\"en\":{\"name\":\"Terms\",\"url\":\"https://id.example.org/terms\"}}}", at: "https://id.example.org")
        await owned.server.requests(atLeast: 1, of: .sync)
        owned.server.releaseSync(
            "{\"next_batch\":\"s1\",\"account_data\":{\"events\":[{\"type\":\"m.identity_server\",\"content\":{\"base_url\":\"https://id.example.org\"}}]},\"rooms\":{\"join\":{}}}")
        await owned.server.requests(atLeast: 2, of: .sync)
        let features = try await Self.features(of: owned)
        let presenter = RecordingTermsPresenter(.accept)

        // Act
        let found = try await features.lookup().lookUp([alice], interaction: .user(presenter), trace: TraceID.random())
        let invited = try await features.invitations().invite([carol], to: room, interaction: .none, trace: TraceID.random())
        guard case .invitingByAddress(let receipt) = invited.first?.outcome else {
            Issue.record("carol's invitation was not recorded by address: \(invited)")
            await owned.end()
            return
        }
        let ended = try await Self.end(of: IntentID(receipt.id), owned: owned)
        await owned.end()

        // Assert
        let invites = identity.requests.filter { $0.operation == .inviteBy3PID }
        let invite = try #require(invites.first)
        #expect(invites.count == 1)
        #expect(ended == .succeeded)
        #expect(found.user(for: alice) == (try UserId("@alice:example.org")))
        #expect(presenter.asked.flatMap(\.policies).map(\.url) == ["https://id.example.org/terms"])
        #expect(
            identity.lines(at: "https://id.example.org").prefix(5) == [
                "POST /_matrix/identity/v2/account/register", "GET /_matrix/identity/v2/hash_details", "GET /_matrix/identity/v2/terms",
                "POST /_matrix/identity/v2/terms", "GET /_matrix/identity/v2/hash_details",
            ])
        #expect(identity.requests.first?.operation == .requestOpenIdToken)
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
            "{\"next_batch\":\"s1\",\"account_data\":{\"events\":[{\"type\":\"m.identity_server\",\"content\":{\"base_url\":\"https://id.example.org\"}}]},\"rooms\":{\"join\":{}}}")
        await owned.server.requests(atLeast: 2, of: .sync)
        let features = try await Self.features(of: owned)
        let runtime = try #require(await owned.runtime.coordinator.runtime(of: owned.account.key))

        // Act
        let validation = try await features.validation()
        let opened = try await validation.requestEmail("alice@example.org", interaction: .none, trace: TraceID.random())
        let confirmed = try await validation.submit(IdentityServerDouble.validationCode, for: opened, interaction: .none, trace: TraceID.random())
        let command = try Command(ThreePidCommand(.bind(opened.binding)), lane: .serial(.accountSecurity), origin: .ui)
        let receipt = try await runtime.submitter.submit(command)
        let reached = try await Self.sentOrEnded(.bind3PID, intent: IntentID(receipt.id), owned: owned, identity: identity)
        await owned.end()

        // Assert
        let bind = try #require(identity.requests.first { $0.operation == .bind3PID })
        #expect(reached == .sent)
        #expect(confirmed)
        #expect(
            try Bind3PIDRequest(json: JSONDocument.parse(Array(bind.body.utf8)).root)
                == Bind3PIDRequest(clientSecret: opened.contact.clientSecret, idServer: "id.example.org", idAccessToken: IdentityAccessToken("id-token-1"), sid: "is-sid-1"))
        #expect(!String(decoding: command.payload.encoded(), as: UTF8.self).contains("id-token"))
    }

    /// Returns once the identity double received a request of `operation`, or the owner's intent `intent` ended or
    /// parked without one: read now and after each commit of the account's owner, never on a clock, so an owner that
    /// never sends ends the wait with the intent's state instead of hanging it.
    private static func sentOrEnded(_ operation: OperationID, intent: IntentID, owned: OwnedAccount, identity: IdentityServerDouble)
        async throws -> IntentReach
    {
        let runtime = try #require(await owned.runtime.coordinator.runtime(of: owned.account.key))
        let readers = runtime.readers
        let reach = await CommitWait.until(feed: runtime.feed) { () async -> IntentReach? in
            if identity.requests.contains(where: { $0.operation == operation }) {
                return .sent
            }
            let header = try? await readers.read { snapshot throws(StoreFailure) in try IntentRecords.header(of: intent, in: snapshot) }.value
            guard case .some(.found(let row)) = header else {
                return nil
            }
            switch row.state {
            case .failed, .parked, .cancelled, .succeeded: return .ended(row.state)
            case .pending, .awaitingObservation: return nil
            }
        }
        return try #require(reach)
    }

    /// The state the owner's intent `intent` ended or parked in: read now and after each commit of the account's owner,
    /// never on a clock.
    private static func end(of intent: IntentID, owned: OwnedAccount) async throws -> IntentState {
        let runtime = try #require(await owned.runtime.coordinator.runtime(of: owned.account.key))
        let readers = runtime.readers
        let state = await CommitWait.until(feed: runtime.feed) { () async -> IntentState? in
            let header = try? await readers.read { snapshot throws(StoreFailure) in try IntentRecords.header(of: intent, in: snapshot) }.value
            guard case .some(.found(let row)) = header else {
                return nil
            }
            switch row.state {
            case .failed, .parked, .cancelled, .succeeded: return row.state
            case .pending, .awaitingObservation: return nil
            }
        }
        return try #require(state)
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

/// How far an owner's intent got: its request reached the server, or it ended or parked without it.
enum IntentReach: Equatable {
    /// The request arrived.
    case sent
    /// The intent reached this state first.
    case ended(IntentState)
}
