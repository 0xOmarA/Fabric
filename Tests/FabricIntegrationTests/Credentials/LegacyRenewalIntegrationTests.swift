import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricNet
import FabricProtocol
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// Every legacy sign-in path asks tuwunel for a refresh token and the owner's refresher renews it silently (owner
/// decision 11, EI 1.9, 1.10, CR-W4-14). L1: tuwunel decides whether a legacy login gets a refresh token and a
/// lifetime (it applies `access_token_ttl`, here 120 s, only to refresh-capable sessions, T3) and accepts the
/// rotation at `POST /refresh`; every request passes the fault proxy, whose log is the oracle for what was sent.
///
/// No test waits for a token to expire: the owner's proactive timer runs on the fixture's owner clock, which the test
/// moves past half the lifetime, and tuwunel accepts a refresh at any time. A sign-in that asked for no refresh token
/// gets none from tuwunel, which each test checks before it drives the timer, so it fails instead of waiting.
@Suite(.scratchDirectory)
struct LegacyRenewalIntegrationTests {
    /// The token policy of every test: access tokens live 120 s, refresh tokens an hour, no reuse grace.
    static let tokens = TokenPolicy.shortLived(access: .seconds(120), refresh: .seconds(3_600), grace: .zero, expiredRefresh: .softLogout)

    /// A password sign-in, a sign-in with a login token generated on another device, and a legacy registration each
    /// get a renewable session with tuwunel's 120 s lifetime, and the proactive refresher renews it once through
    /// `POST /refresh` without any 401: the stored pair rotates to the next generation and the new access token
    /// reaches `whoami` as the same device.
    @Test(arguments: LegacySignIn.allCases)
    func legacySignInRenewsThroughTheRefresher(_ signIn: LegacySignIn) async throws {
        try await SessionFixture.with(tokens: Self.tokens, suite: "a118-\(signIn)", signIn: signIn.session) { fixture in
            // Arrange
            guard case .issued(let refresh) = fixture.session.tokens.refresh else {
                Issue.record("tuwunel issued no refresh token to the \(signIn) sign-in")
                return
            }

            // Act
            let renewal = try await LegacyRenewal.run(fixture)
            let owner = await fixture.whoami()

            // Assert
            #expect(signIn == .registration || fixture.session.userId == fixture.alice.userID)
            #expect(fixture.session.deviceId != fixture.alice.deviceID)
            #expect(fixture.session.api == .legacy)
            #expect(fixture.session.tokens.lifetime == .limited(.seconds(120)))
            #expect(renewal.refreshPosts == 1)
            #expect(renewal.rejections == 0)
            #expect(renewal.row.generation == (try CredentialGeneration(1)))
            #expect(renewal.schedule == renewal.row.schedule)
            #expect(renewal.row.access != fixture.session.tokens.access)
            #expect(renewal.row.refresh != .issued(refresh))
            #expect(try owner.get().userId == fixture.session.userId)
            #expect(try owner.get().deviceId == fixture.session.deviceId)
        }
    }

    /// A same-device password re-login of the soft-logged-out account gets a new renewable pair for the same device:
    /// the refresher adopts it with tuwunel's refresh token, and the proactive refresher then renews it once through
    /// `POST /refresh`, so the resumed session no longer ends at its next expiry.
    @Test func sameDeviceReloginRenewsThroughTheRefresher() async throws {
        try await SessionFixture.with(tokens: Self.tokens, suite: "a118-relogin", signIn: .password) { fixture in
            // Arrange
            let keys = DeviceIdentityKeys(ed25519: "a118EdKey", curve25519: "a118CurveKey")
            _ = try await fixture.coordinator.send(
                UploadKeys(request: UploadKeysRequest(deviceKeys: try LegacyRenewal.deviceKeys(fixture.session, keys))), scope: fixture.scope,
                options: SendOptions(trace: .random()))
            guard case .found(let active) = try await fixture.registry.account(fixture.account),
                case .applied(let softLoggedOut) = try await fixture.registry.transition(
                    fixture.account, from: active.sequence, to: .softLoggedOut(.serverRequested))
            else {
                Issue.record("the account could not be soft logged out")
                return
            }
            let outcome = try await fixture.flows.reauthenticate(
                softLoggedOut, with: .password(Passphrase(fixture.alice.password)), keys: keys, refresher: try fixture.owner.refresher,
                registry: fixture.registry)
            let adopted = try await fixture.row()
            guard case .issued(let refresh) = adopted.refresh else {
                Issue.record("tuwunel issued no refresh token to the re-login")
                return
            }

            // Act
            let renewal = try await LegacyRenewal.run(fixture)
            let owner = await fixture.whoami()

            // Assert
            #expect(outcome == .resumed(try CredentialGeneration(1)))
            #expect(adopted.access != fixture.session.tokens.access)
            #expect(renewal.refreshPosts == 1)
            #expect(renewal.rejections == 0)
            #expect(renewal.row.generation == (try CredentialGeneration(2)))
            #expect(renewal.row.refresh != .issued(refresh))
            #expect(try owner.get().deviceId == fixture.session.deviceId)
            #expect(try await fixture.stage() == .active)
        }
    }
}

/// A legacy sign-in path a session fixture signs in with.
enum LegacySignIn: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// `m.login.password`.
    case password
    /// `m.login.token` with a token generated by another of the user's sessions (`POST /login/get_token`).
    case loginToken
    /// Legacy registration of a new user through tuwunel's UIA (registration token).
    case registration

    /// The fixture's sign-in of this path.
    var session: SessionSignIn {
        switch self {
        case .password: .password
        case .loginToken: .loginToken
        case .registration: .registration
        }
    }

    /// The case name, so a failing case says which path it was.
    var testDescription: String { rawValue }
}

/// How a session fixture signs in (`SessionFixture.with(signIn:)`): OAuth on tuwunel's native OIDC server, or one of
/// the legacy `/login` and `/register` paths through the same `SignInFlows`.
enum SessionSignIn: Sendable {
    /// The authorisation code grant through the test browser.
    case oauth
    /// `POST /login` with the user's password.
    case password
    /// `POST /login` with a login token the user's harness session generated.
    case loginToken
    /// `POST /register` for a new user, answering the registration-token stage with the instance's token.
    case registration

    /// Signs in on `homeserver` (the proxy in front of `instance`) as `alice`, or as a new user for registration.
    func session(
        flows: SignInFlows, metadata: AuthServerMetadata, homeserver: HomeserverURL, instance: TuwunelInstance, alice: TestAccount
    ) async throws -> SignedInSession {
        let localpart = String(alice.userID.rawValue.dropFirst().prefix { $0 != ":" })
        switch self {
        case .oauth:
            return try await flows.signInWithOAuth(metadata: metadata, on: homeserver)
        case .password:
            return try await flows.signIn(user: .user(localpart), password: Passphrase(alice.password), on: homeserver)
        case .loginToken:
            let token = try await Self.generatedLoginToken(instance: instance, alice: alice, localpart: localpart)
            return try await flows.signIn(loginToken: token, on: homeserver)
        case .registration:
            let configuration = try String(contentsOf: instance.directory.appending(path: "tuwunel.toml"), encoding: .utf8)
            guard let match = configuration.firstMatch(of: /registration_token = "([^"]+)"/) else {
                throw SessionSignInError.noRegistrationToken
            }
            return try await flows.register(
                username: "carol\(UUID().uuidString.prefix(8).lowercased())", password: try StrongPassword("Carol-secret-1"),
                on: ValidationHosts(homeserver: homeserver, identityServer: nil, issuer: nil),
                responder: RegistrationTokenResponder(token: String(match.output.1)))
        }
    }

    /// A login token for `alice` from `POST /login/get_token` straight at tuwunel, its UIA answered with her password.
    private static func generatedLoginToken(instance: TuwunelInstance, alice: TestAccount, localpart: String) async throws -> String {
        let path = "/_matrix/client/v1/login/get_token"
        let challenge = try await instance.request(RawAdminRequest(method: .post, path: path, body: [:]), as: alice)
        let session = try challenge.document().root.decode(String.self, at: "session")
        let answer = try await instance.request(
            RawAdminRequest(
                method: .post, path: path,
                body: [
                    "auth": [
                        "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(localpart)],
                        "password": .string(alice.password), "session": .string(session),
                    ]
                ]),
            as: alice
        ).requiring(status: 200..<300, path: "login/get_token")
        return try answer.document().root.decode(String.self, at: "login_token")
    }
}

/// Why a session fixture could not sign in.
enum SessionSignInError: Error {
    /// The instance's configuration names no registration token.
    case noRegistrationToken
}

/// A UIA responder that answers the registration-token stage with one token and cancels anything else.
struct RegistrationTokenResponder: UIAResponder {
    /// The instance's registration token.
    let token: String

    /// The token for its stage, a cancel otherwise.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        switch request.step {
        case .collectRegistrationToken: .registrationToken(token)
        default: .cancel
        }
    }
}

/// One proactive renewal of a fixture's session and what the proxy and the store showed afterwards.
struct LegacyRenewal {
    /// How many `POST /refresh` requests the proxy saw.
    let refreshPosts: Int
    /// How many requests the proxy answered 401.
    let rejections: Int
    /// The schedule the refresher published after the renewal.
    let schedule: TokenSchedule?
    /// The stored credentials afterwards.
    let row: CredentialsSnapshot

    /// Lets the owner's estimate see a server `Date`, starts the proactive timer after a committed first segment,
    /// moves the owner clock 61 s (past half of the 120 s lifetime) and waits for the refresher's next schedule.
    static func run(_ fixture: SessionFixture) async throws -> LegacyRenewal {
        let owner = try fixture.owner
        let seen = try await fixture.coordinator.read(GetVersions(), scope: fixture.scope, options: ReadOptions(base: SendOptions(trace: .random())))
        owner.estimate.observe(seen.serverDate)
        let mark = try await fixture.logMark()
        let timer = ProactiveRefreshTimer(refresher: owner.refresher, time: fixture.ownerClocks.timeSource)
        let moments = TrackedStream<RefreshMoment>.makeStream()
        let feed = moments.continuation
        var schedules = owner.refresher.scheduleChanges().makeAsyncIterator()
        let schedule = await withTaskGroup(of: Void.self) { group -> TokenSchedule? in
            group.addTask { await timer.run(moments.stream) }
            feed.yield(.firstSegmentCommitted)
            await fixture.ownerClocks.continuous.sleepers(atLeast: 1)
            await fixture.ownerClocks.advance(by: .seconds(61))
            let next = await schedules.next()
            feed.finish()
            await group.waitForAll()
            return next
        }
        let log = try await fixture.proxy.log(since: mark)
        return LegacyRenewal(
            refreshPosts: log.filter { $0.method == "POST" && $0.path == "/_matrix/client/v3/refresh" }.count,
            rejections: log.filter { $0.status == 401 }.count, schedule: schedule, row: try await fixture.row())
    }

    /// The `device_keys` object of `session`'s device with `keys`, for the continuity check to find.
    static func deviceKeys(_ session: SignedInSession, _ keys: DeviceIdentityKeys) throws -> DeviceKeysObject {
        let device = session.deviceId.rawValue
        return DeviceKeysObject(
            userId: session.userId, deviceId: session.deviceId, algorithms: [],
            keys: KeyMap(entries: [
                KeyMapEntry(id: KeyID(algorithm: .ed25519, identifier: device), value: keys.ed25519),
                KeyMapEntry(id: KeyID(algorithm: .curve25519, identifier: device), value: keys.curve25519),
            ]),
            signatures: Signatures(signers: [
                SignaturesBySigner(
                    userId: session.userId,
                    signatures: KeyMap(entries: [KeyMapEntry(id: KeyID(algorithm: .ed25519, identifier: device), value: "a118Signature")]))
            ]))
    }
}
