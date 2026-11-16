import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// Same-device re-authentication of a soft-logged-out account, its continuity check, and how it ends every session
/// it does not keep (EI 1.11, A5; CR-W4-12): with the API that issued it, `POST /logout` for a password login and
/// RFC 7009 revocation of the access and then the refresh token for an OAuth one, never the legacy logout for an
/// OAuth token. Only an answer proving another account or another device ends a session (audits once-and-order-4 A-4
/// and -5 G-1): a check that fails for a reason that can pass is tried again until it is answered, and a check that
/// cannot be made, a refused one, a cancelled one, or a pair the store cannot take end nothing, so this Mac's device and
/// its keys stay at the server. Weaker oracle: the server answers are scripted; `LegacyRenewalIntegrationTests` and
/// `CredentialRefreshIntegrationTests` re-authenticate against tuwunel.
@Suite(.scratchDirectory)
struct ReauthenticationEndingTests {
    /// A password re-login whose device is listed with another Curve25519 key fails the check: the new token is
    /// logged out with `POST /logout` under itself, no revocation is sent, the account retires with
    /// `keysMissingAfterReauth`, and the stored tokens are untouched.
    @Test func passwordReloginWithChangedKeysRetiresTheStoreAndLogsTheNewTokenOut() async throws {
        // Arrange
        let fixture = try await Self.softLoggedOut()
        fixture.sender.script(.login, try Self.login(device: "ALICEDEVICE"))
        fixture.sender.script(.queryKeys, .value(try Self.keys(device: "ALICEDEVICE", curve: "another-key")))
        fixture.sender.script(.logout, .value(JSONObject()))
        let flows = await Self.flows(fixture, browser: Self.unusableBrowser())
        let row = try await fixture.registryRow()

        // Act
        let outcome = try await flows.reauthenticate(
            row, with: .password(Passphrase("secret")), keys: Self.identityKeys, refresher: fixture.refresher, registry: fixture.registry)
        let stored = try await fixture.row()
        let stage = try await fixture.stage()
        await fixture.writer.release()

        // Assert
        #expect(outcome == .deviceReplaced)
        #expect(stage == .retired(.deviceRevoked(.keysMissingAfterReauth)))
        #expect(stored.access == AccessToken("access-0"))
        #expect(stored.generation == .initial)
        #expect(fixture.sender.sessionEndings == [RequestShape.logout(with: "access-new", of: Self.homeserver)])
    }

    /// An OAuth re-authentication that signs in as another user revokes that session's access token and then its
    /// refresh token at the metadata's revocation endpoint with the registered client ID, sends no `POST /logout`,
    /// and leaves the account and its tokens untouched.
    @Test func oauthReauthAsAnotherUserRevokesAccessThenRefreshAndSendsNoLogout() async throws {
        // Arrange
        let fixture = try await Self.softLoggedOut()
        Self.scriptOAuth(fixture.sender, whoami: try Self.owner("@bob:example.org"))
        let flows = await Self.flows(fixture, browser: Self.oauthBrowser())
        let row = try await fixture.registryRow()
        let metadata = try Self.metadata()

        // Act
        let failure = await Self.failure { () async throws(ReauthFailure) -> ReauthOutcome in
            try await flows.reauthenticate(row, with: .oauth(metadata), keys: Self.identityKeys, refresher: fixture.refresher, registry: fixture.registry)
        }
        let stored = try await fixture.row()
        let stage = try await fixture.stage()
        await fixture.writer.release()

        // Assert
        #expect(failure == .differentUser(try UserId("@bob:example.org")))
        #expect(fixture.sender.sessionEndings == (try Self.revocations()))
        #expect(stage == row.stage)
        #expect(stored.access == AccessToken("access-0"))
    }

    /// An OAuth re-authentication whose `/keys/query` lists the device with other keys retires the store and
    /// revokes the new access and refresh tokens; no `POST /logout` is sent.
    @Test func oauthReauthWithBrokenContinuityRevokesTheNewTokens() async throws {
        // Arrange
        let fixture = try await Self.softLoggedOut()
        Self.scriptOAuth(fixture.sender, whoami: try Self.owner())
        fixture.sender.script(.queryKeys, .value(try Self.keys(device: "ALICEDEVICE", curve: "another-key")))
        let flows = await Self.flows(fixture, browser: Self.oauthBrowser())
        let row = try await fixture.registryRow()

        // Act
        let outcome = try await flows.reauthenticate(
            row, with: .oauth(try Self.metadata()), keys: Self.identityKeys, refresher: fixture.refresher, registry: fixture.registry)
        let stage = try await fixture.stage()
        await fixture.writer.release()

        // Assert
        #expect(outcome == .deviceReplaced)
        #expect(stage == .retired(.deviceRevoked(.keysMissingAfterReauth)))
        #expect(fixture.sender.sessionEndings == (try Self.revocations()))
    }

    /// An OAuth re-authentication whose continuity query the server refuses (403, final) leaves the account soft logged
    /// out and ends nothing: the new session is this Mac's own device, so its tokens are dropped unused.
    @Test func oauthReauthWhoseContinuityQueryIsRefusedEndsNothing() async throws {
        // Arrange
        let fixture = try await Self.softLoggedOut()
        Self.scriptOAuth(fixture.sender, whoami: try Self.owner())
        fixture.sender.script(.queryKeys, .failure(.rejected(.forbidden, status: 403)))
        let flows = await Self.flows(fixture, browser: Self.oauthBrowser())
        let row = try await fixture.registryRow()
        let metadata = try Self.metadata()

        // Act
        let failure = await Self.failure { () async throws(ReauthFailure) -> ReauthOutcome in
            try await flows.reauthenticate(row, with: .oauth(metadata), keys: Self.identityKeys, refresher: fixture.refresher, registry: fixture.registry)
        }
        let stage = try await fixture.stage()
        await fixture.writer.release()

        // Assert
        #expect(failure == .continuityUnchecked(.rejected(.forbidden, status: 403)))
        #expect(stage == row.stage)
        #expect(fixture.sender.sessionEndings.isEmpty)
    }

    /// An OAuth re-authentication that passes the continuity check but whose pair the store cannot take (the owner's
    /// writer was released, so the refresher's write is fenced) ends nothing: the device and its keys are kept.
    @Test func oauthReauthWhoseStoreAdoptFailsEndsNothing() async throws {
        // Arrange
        let fixture = try await Self.softLoggedOut()
        Self.scriptOAuth(fixture.sender, whoami: try Self.owner())
        fixture.sender.script(.queryKeys, .value(try Self.keys(device: "ALICEDEVICE", curve: "curve-key")))
        let flows = await Self.flows(fixture, browser: Self.oauthBrowser())
        let row = try await fixture.registryRow()
        let metadata = try Self.metadata()
        await fixture.writer.release()

        // Act
        let failure = await Self.failure { () async throws(ReauthFailure) -> ReauthOutcome in
            try await flows.reauthenticate(row, with: .oauth(metadata), keys: Self.identityKeys, refresher: fixture.refresher, registry: fixture.registry)
        }
        let stage = try await fixture.stage()
        let storeFailed = if case .store = failure { true } else { false }

        // Assert
        #expect(storeFailed, "\(String(describing: failure))")
        #expect(stage == row.stage)
        #expect(fixture.sender.sessionEndings.isEmpty)
    }

    /// The continuity check fails once for each kind of reason that can pass (502, no connection, a timeout, the server's
    /// limit), on both ways of signing in again (a password and OAuth): the same query goes again after the growing pause
    /// (none for the limit, whose wait the coordinator holds), the session resumes on this Mac's own device, nothing is
    /// ended, and the page heard that it was checking, then trying again, then checking.
    @Test(arguments: ReloginWay.allCases, passingFailures)
    func continuityCheckThatFailsForAPassingReasonGoesAgainAndKeepsTheDevice(way: ReloginWay, failure: NetworkFailure) async throws {
        // Arrange
        let fixture = try await Self.softLoggedOut()
        try Self.script(way, on: fixture.sender)
        fixture.sender.script(.queryKeys, .failure(failure))
        fixture.sender.script(.queryKeys, .value(try Self.keys(device: "ALICEDEVICE", curve: "curve-key")))
        let pauses = ManualTimeSource()
        let flows = await Self.flows(fixture, browser: way == .oauth ? Self.oauthBrowser() : Self.unusableBrowser(), pauses: pauses)
        let row = try await fixture.registryRow()
        let method = try way.method()
        let observer = HeardSteps()
        let expected: [Duration] = if case .rateLimited = failure { [] } else { [.seconds(2)] }

        // Act
        let (result, waited) = await Self.driving(pauses, through: expected.count) { () async throws(ReauthFailure) -> ReauthOutcome in
            try await flows.reauthenticate(
                row, with: method, keys: Self.identityKeys, refresher: fixture.refresher, registry: fixture.registry, observer: observer)
        }
        await fixture.writer.release()

        // Assert
        #expect(result == .success(.resumed(try CredentialGeneration(1))))
        #expect(waited == expected)
        #expect(fixture.sender.requests(.queryKeys).count == 2)
        #expect(fixture.sender.sessionEndings.isEmpty)
        #expect(observer.steps == way.stepsBeforeTheCheck + [.finishing, .retrying, .finishing])
    }

    /// The continuity check keeps failing with 502 past the minute a finishing request is otherwise given: it goes on, on
    /// the growing pause up to the profile's cap (2, 4, 8, 16, 32, then 60 s), until the server answers, and the session
    /// resumes with nothing ended.
    @Test func continuityCheckGoesOnUntilItIsAnswered() async throws {
        // Arrange
        let fixture = try await Self.softLoggedOut()
        try Self.script(.password, on: fixture.sender)
        fixture.sender.script(.queryKeys, .failure(.serverUnavailable(status: 502)), times: 7)
        fixture.sender.script(.queryKeys, .value(try Self.keys(device: "ALICEDEVICE", curve: "curve-key")))
        let pauses = ManualTimeSource()
        let flows = await Self.flows(fixture, browser: Self.unusableBrowser(), pauses: pauses)
        let row = try await fixture.registryRow()

        // Act
        let (result, waited) = await Self.driving(pauses, through: 7) { () async throws(ReauthFailure) -> ReauthOutcome in
            try await flows.reauthenticate(
                row, with: .password(Passphrase("secret")), keys: Self.identityKeys, refresher: fixture.refresher, registry: fixture.registry)
        }
        await fixture.writer.release()

        // Assert
        #expect(result == .success(.resumed(try CredentialGeneration(1))))
        #expect(waited == [.seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(32), .seconds(60), .seconds(60)])
        #expect(fixture.sender.requests(.queryKeys).count == 8)
        #expect(fixture.sender.sessionEndings.isEmpty)
    }

    /// Cancel while the continuity check waits to go again, on both ways of signing in again: the attempt ends as an
    /// unchecked continuity, nothing is ended, the account stays soft logged out and its stored tokens are untouched.
    @Test(arguments: ReloginWay.allCases)
    func cancellingTheContinuityCheckEndsNothing(way: ReloginWay) async throws {
        // Arrange
        let fixture = try await Self.softLoggedOut()
        try Self.script(way, on: fixture.sender)
        fixture.sender.script(.queryKeys, .failure(.serverUnavailable(status: 503)), times: 3)
        let pauses = ManualTimeSource()
        let flows = await Self.flows(fixture, browser: way == .oauth ? Self.oauthBrowser() : Self.unusableBrowser(), pauses: pauses)
        let row = try await fixture.registryRow()
        let method = try way.method()

        // Act
        let (result, _) = await Self.driving(pauses, through: 0, thenCancel: true) { () async throws(ReauthFailure) -> ReauthOutcome in
            try await flows.reauthenticate(row, with: method, keys: Self.identityKeys, refresher: fixture.refresher, registry: fixture.registry)
        }
        let stored = try await fixture.row()
        let stage = try await fixture.stage()
        await fixture.writer.release()

        // Assert
        #expect(result == .failure(.continuityUnchecked(.cancelled)))
        #expect(fixture.sender.requests(.queryKeys).count == 1)
        #expect(fixture.sender.sessionEndings.isEmpty)
        #expect(stage == row.stage)
        #expect(stored.access == AccessToken("access-0"))
    }

    /// OAuth's `whoami` with the new token fails once with 502 during Sign In Again: it goes again after 2 s, the device is
    /// confirmed, the session resumes, and nothing is revoked.
    @Test func oauthReauthWhoseIdentityCheckFailsOnceGoesAgainAndKeepsTheDevice() async throws {
        // Arrange
        let fixture = try await Self.softLoggedOut()
        fixture.sender.script(.oauthRegister, .value(OAuthClientRegistration(clientId: "client-1")))
        fixture.sender.script(
            .oauthToken,
            .value(OAuthTokenResponse(accessToken: AccessToken("access-new"), tokenType: "Bearer", expiresIn: 300, refreshToken: RefreshToken("refresh-new"))))
        fixture.sender.script(.getTokenOwner, .failure(.serverUnavailable(status: 502)))
        fixture.sender.script(.getTokenOwner, try Self.owner())
        fixture.sender.script(.queryKeys, .value(try Self.keys(device: "ALICEDEVICE", curve: "curve-key")))
        let pauses = ManualTimeSource()
        let flows = await Self.flows(fixture, browser: Self.oauthBrowser(), pauses: pauses)
        let row = try await fixture.registryRow()
        let metadata = try Self.metadata()

        // Act
        let (result, waited) = await Self.driving(pauses, through: 1) { () async throws(ReauthFailure) -> ReauthOutcome in
            try await flows.reauthenticate(row, with: .oauth(metadata), keys: Self.identityKeys, refresher: fixture.refresher, registry: fixture.registry)
        }
        await fixture.writer.release()

        // Assert
        #expect(result == .success(.resumed(try CredentialGeneration(1))))
        #expect(waited == [.seconds(2)])
        #expect(fixture.sender.sessionEndings.isEmpty)
    }

    /// An OAuth re-authentication whose server grants a device other than the account's revokes that device's tokens
    /// before reporting the mismatch, and asks nothing else with them.
    @Test func oauthReauthGrantingAnotherDeviceRevokesTheIssuedTokens() async throws {
        // Arrange
        let fixture = try await Self.softLoggedOut()
        Self.scriptOAuth(fixture.sender, whoami: try Self.owner(on: "OTHERDEVICE"))
        let flows = await Self.flows(fixture, browser: Self.oauthBrowser())
        let row = try await fixture.registryRow()
        let metadata = try Self.metadata()

        // Act
        let failure = await Self.failure { () async throws(ReauthFailure) -> ReauthOutcome in
            try await flows.reauthenticate(row, with: .oauth(metadata), keys: Self.identityKeys, refresher: fixture.refresher, registry: fixture.registry)
        }
        let stage = try await fixture.stage()
        await fixture.writer.release()

        // Assert
        #expect(failure == .oauth(.deviceMismatch(requested: try DeviceId("ALICEDEVICE"), granted: try DeviceId("OTHERDEVICE"))))
        #expect(stage == row.stage)
        #expect(fixture.sender.requests(.queryKeys).isEmpty)
        #expect(fixture.sender.sessionEndings == (try Self.revocations()))
    }

    /// An OAuth re-authentication whose `whoami` the server refuses cannot learn whose tokens it holds, but asked them for
    /// this Mac's own device, so it ends nothing: the tokens are dropped unused and the device is kept.
    @Test func oauthReauthWhoseIdentityCheckIsRefusedEndsNothing() async throws {
        // Arrange
        let fixture = try await Self.softLoggedOut()
        Self.scriptOAuth(fixture.sender, whoami: .failure(.rejected(.forbidden, status: 403)))
        let flows = await Self.flows(fixture, browser: Self.oauthBrowser())
        let row = try await fixture.registryRow()
        let metadata = try Self.metadata()

        // Act
        let failure = await Self.failure { () async throws(ReauthFailure) -> ReauthOutcome in
            try await flows.reauthenticate(row, with: .oauth(metadata), keys: Self.identityKeys, refresher: fixture.refresher, registry: fixture.registry)
        }
        let stage = try await fixture.stage()
        await fixture.writer.release()

        // Assert
        #expect(failure == .oauth(.identity(.rejected(.forbidden, status: 403))))
        #expect(stage == row.stage)
        #expect(fixture.sender.sessionEndings.isEmpty)
    }

    /// The homeserver of the fixture's account.
    private static let homeserver = try! HomeserverURL(validating: "https://example.org")

    /// A refresher fixture whose account the registry holds soft logged out, as a server-requested soft logout leaves it.
    private static func softLoggedOut() async throws -> RefresherFixture {
        let fixture = try await RefresherFixture.make()
        let active = try await fixture.registryRow()
        _ = try await fixture.registry.transition(fixture.account, from: active.sequence, to: .softLoggedOut(.serverRequested))
        return fixture
    }

    /// The executor over the fixture's sender, presenting `browser`, pausing its retries exactly (no jitter) on `pauses`, a
    /// clock of its own (the fixture's clock when none is given), so that the only sleeps on it are the executor's.
    private static func flows(_ fixture: RefresherFixture, browser: ScriptedBrowser, pauses: ManualTimeSource? = nil) async -> SignInFlows {
        SignInFlows(
            sender: fixture.sender, authenticator: browser, channel: .tests, estimate: fixture.estimate,
            time: (pauses ?? fixture.time).timeSource, jitter: .none)
    }

    /// The failures a check meets that can pass: a 502, no connection, a timeout, the server's limit.
    static let passingFailures: [NetworkFailure] = [
        .serverUnavailable(status: 502), .connectivity(.noPath), .outcomeUnknown(.timedOutAfterSend), .rateLimited(retryAfter: .seconds(1)),
    ]

    /// Scripts the sign-in part of `way`: a password login for this Mac's device, or OAuth whose `whoami` names it.
    private static func script(_ way: ReloginWay, on sender: ScriptedSender) throws {
        switch way {
        case .password:
            sender.script(.login, try login(device: "ALICEDEVICE"))
            sender.script(.logout, .value(JSONObject()))
        case .oauth:
            scriptOAuth(sender, whoami: try owner())
        }
    }

    /// Runs `body` while a driver moves `pauses` through `count` sleeps of the executor, each to its deadline, and with
    /// `thenCancel` cancels `body` once it sleeps again; a sleep after the expected ones is an issue and cancels `body`.
    /// The driver is cancelled when `body` ends, so neither a missing nor an extra pause leaves the test waiting.
    private static func driving(
        _ pauses: ManualTimeSource, through count: Int, thenCancel: Bool = false,
        _ body: @escaping @Sendable () async throws(ReauthFailure) -> ReauthOutcome
    ) async -> (Result<ReauthOutcome, ReauthFailure>, [Duration]) {
        let work = Task { () async -> Result<ReauthOutcome, ReauthFailure> in
            do throws(ReauthFailure) {
                return .success(try await body())
            } catch {
                return .failure(error)
            }
        }
        let driver = Task { () async -> [Duration] in
            var waited: [Duration] = []
            for _ in 0..<count {
                guard await pauses.continuous.sleepers(atLeast: 1) == .reached, let next = pauses.continuous.nextDeadline else {
                    return waited
                }
                waited.append(next.after)
                await pauses.advance(by: next.after)
            }
            if await pauses.continuous.sleepers(atLeast: 1) == .reached {
                if !thenCancel {
                    Issue.record("the re-authentication slept again after the \(count) pauses expected")
                }
                work.cancel()
            }
            return waited
        }
        let result = await work.value
        driver.cancel()
        return (result, await driver.value)
    }

    /// A browser no session can use: the password tests never present one.
    private static func unusableBrowser() async -> ScriptedBrowser {
        await ScriptedBrowser { _, _ in .failure(.presentationUnavailable) }
    }

    /// A browser that completes every authorisation with its own `state` and code `code-1`.
    private static func oauthBrowser() async -> ScriptedBrowser {
        await ScriptedBrowser { request, _ in
            let state = ScriptedBrowser.query("state", of: request.url) ?? ""
            return .success(.callback(URL(string: "\(Channel.tests.bundleIdentifier):/oauth/callback?state=\(state)&code=code-1")!))
        }
    }

    /// Scripts an OAuth re-authentication: the client registration (`client-1`), the code exchange issuing
    /// `access-new` and `refresh-new`, `whoami` answering `whoami`, and two revocation answers.
    private static func scriptOAuth(_ sender: ScriptedSender, whoami: ScriptedAnswer) {
        sender.script(.oauthRegister, .value(OAuthClientRegistration(clientId: "client-1")))
        sender.script(
            .oauthToken,
            .value(
                OAuthTokenResponse(
                    accessToken: AccessToken("access-new"), tokenType: "Bearer", expiresIn: 300, refreshToken: RefreshToken("refresh-new"))))
        sender.script(.getTokenOwner, whoami)
        sender.script(.oauthRevoke, .value(EmptyResponse()), times: 2)
    }

    /// A `whoami` answer naming `user` on `device`.
    private static func owner(_ user: String = "@alice:example.org", on device: String = "ALICEDEVICE") throws -> ScriptedAnswer {
        .value(GetTokenOwnerResponse(userId: try UserId(user), deviceId: try DeviceId(device)))
    }

    /// The authorisation server of the OAuth tests, with registration and a revocation endpoint.
    private static func metadata() throws -> AuthServerMetadata {
        AuthServerMetadata(
            issuer: "https://auth.example.org/", authorizationEndpoint: try EndpointURL("https://auth.example.org/authorize"),
            tokenEndpoint: try EndpointURL("https://auth.example.org/token"), revocationEndpoint: try EndpointURL("https://auth.example.org/revoke"),
            registrationEndpoint: try EndpointURL("https://auth.example.org/register"))
    }

    /// The requests that end the new OAuth session: the access token's revocation, then the refresh token's, with
    /// `client-1` at the metadata's revocation endpoint, sent anonymously for the account's homeserver.
    private static func revocations() throws -> [RequestShape] {
        let endpoint = try EndpointURL("https://auth.example.org/revoke")
        return [
            .revocation(of: "access-new", hint: "access_token", clientId: "client-1", at: endpoint, for: homeserver),
            .revocation(of: "refresh-new", hint: "refresh_token", clientId: "client-1", at: endpoint, for: homeserver),
        ]
    }

    /// The failure `body` throws, or `nil` when it returns.
    private static func failure(_ body: () async throws(ReauthFailure) -> ReauthOutcome) async -> ReauthFailure? {
        do {
            _ = try await body()
            return nil
        } catch {
            return error
        }
    }

    /// The store's identity keys.
    private static let identityKeys = DeviceIdentityKeys(ed25519: "ed-key", curve25519: "curve-key")

    /// A login answer for `device` without a refresh token.
    private static func login(device: String) throws -> ScriptedAnswer {
        .value(LoginResponse(userId: try UserId("@alice:example.org"), accessToken: AccessToken("access-new"), deviceId: try DeviceId(device)))
    }

    /// A `/keys/query` answer listing alice's `device` with `ed-key` and `curve`.
    private static func keys(device: String, curve: String) throws -> QueryKeysResponse {
        let user = try UserId("@alice:example.org")
        let object = DeviceKeysObject(
            userId: user, deviceId: try DeviceId(device), algorithms: [],
            keys: KeyMap(entries: [
                KeyMapEntry(id: KeyID(algorithm: .ed25519, identifier: device), value: "ed-key"),
                KeyMapEntry(id: KeyID(algorithm: .curve25519, identifier: device), value: curve),
            ]),
            signatures: Signatures(signers: []))
        return QueryKeysResponse(deviceKeys: JSONMap([JSONKey(user.rawValue): JSONMap([JSONKey(device): object])]))
    }
}

/// A way of signing in again, for the tests that hold on both.
enum ReloginWay: CaseIterable, Sendable, CustomTestStringConvertible {
    /// The account password: legacy `POST /login` naming the device.
    case password
    /// OAuth with the device's scope.
    case oauth

    /// The name the test runner shows.
    var testDescription: String {
        self == .password ? "password" : "OAuth"
    }

    /// The re-authentication's method.
    func method() throws -> ReauthMethod {
        switch self {
        case .password:
            .password(Passphrase("secret"))
        case .oauth:
            .oauth(
                AuthServerMetadata(
                    issuer: "https://auth.example.org/", authorizationEndpoint: try EndpointURL("https://auth.example.org/authorize"),
                    tokenEndpoint: try EndpointURL("https://auth.example.org/token"), revocationEndpoint: try EndpointURL("https://auth.example.org/revoke"),
                    registrationEndpoint: try EndpointURL("https://auth.example.org/register")))
        }
    }

    /// What the page hears before the continuity check: OAuth's browser handing back.
    var stepsBeforeTheCheck: [SignInFinishStep] {
        self == .password ? [] : [.finishing]
    }
}

/// The steps an observer heard, in order.
private final class HeardSteps: SignInFinishObserver {
    /// The steps.
    private let heard = Mutex<[SignInFinishStep]>([])

    /// The steps so far.
    var steps: [SignInFinishStep] {
        heard.withLock { $0 }
    }

    /// Records `step`.
    func finishing(_ step: SignInFinishStep) async {
        heard.withLock { $0.append(step) }
    }
}
