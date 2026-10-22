import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// Same-device re-authentication of a soft-logged-out account and its continuity check (EI 1.11, A5). Weaker
/// oracle: the server answers are scripted; the integration suite re-authenticates against tuwunel.
@Suite(.scratchDirectory)
struct ReauthenticationTests {
    /// A re-login naming the account's device whose `/keys/query` lists the same identity keys stores the new
    /// pair as the next generation and makes the account `active` again.
    @Test func matchingKeysResumeTheSessionAsTheNextGeneration() async throws {
        // Arrange
        let fixture = try await Self.softLoggedOut()
        fixture.sender.script(.login, try Self.login(device: "ALICEDEVICE"))
        fixture.sender.script(.queryKeys, .value(try Self.keys(device: "ALICEDEVICE", curve: "curve-key")))
        let flows = await Self.flows(fixture, browser: Self.unusableBrowser())
        let row = try await fixture.custody.registryRow(fixture.registry)

        // Act
        let outcome = try await flows.reauthenticate(
            row, with: .password(Passphrase("secret")), keys: Self.identityKeys, refresher: fixture.refresher,
            registry: fixture.registry)
        let stored = try await fixture.row()
        let stage = try await fixture.stage()
        await fixture.writer.release()

        // Assert
        let body = try JSONDocument.parse(try #require(fixture.sender.requests(.login).first?.body)).root
        #expect(try body.decode(String.self, at: "device_id") == "ALICEDEVICE")
        #expect(outcome == .resumed(try CredentialGeneration(1)))
        #expect(stage == .active)
        #expect(stored.access == AccessToken("access-new"))
        #expect(stored.refreshState == .idle)
        #expect(fixture.sender.requests(.logout).isEmpty)
    }

    /// A device listed with another Curve25519 key fails the check: the new token is logged out, the account
    /// retires with `keysMissingAfterReauth`, and the stored tokens are untouched.
    @Test func changedKeysRetireTheStoreAndLogTheNewTokenOut() async throws {
        // Arrange
        let fixture = try await Self.softLoggedOut()
        fixture.sender.script(.login, try Self.login(device: "ALICEDEVICE"))
        fixture.sender.script(.queryKeys, .value(try Self.keys(device: "ALICEDEVICE", curve: "another-key")))
        fixture.sender.script(.logout, .value(JSONObject()))
        let flows = await Self.flows(fixture, browser: Self.unusableBrowser())
        let row = try await fixture.custody.registryRow(fixture.registry)

        // Act
        let outcome = try await flows.reauthenticate(
            row, with: .password(Passphrase("secret")), keys: Self.identityKeys, refresher: fixture.refresher,
            registry: fixture.registry)
        let stored = try await fixture.row()
        let stage = try await fixture.stage()
        await fixture.writer.release()

        // Assert
        #expect(outcome == .deviceReplaced)
        #expect(stage == .retired(.deviceRevoked(.keysMissingAfterReauth)))
        #expect(stored.access == AccessToken("access-0"))
        #expect(stored.generation == .initial)
        guard case .provisional(let credential) = fixture.sender.requests(.logout).first?.scope else {
            Issue.record("the new token was not logged out")
            return
        }
        #expect(credential.token == AccessToken("access-new"))
        #expect(fixture.sender.requests(.oauthRevoke).isEmpty)
    }

    /// An OAuth re-authentication that signs in as another user ends that session with the API that issued it:
    /// the access token and then the refresh token are revoked at the metadata's revocation endpoint with the
    /// registered client ID, and no legacy `POST /logout` is sent; the account and its tokens are untouched.
    @Test func oauthReauthAsAnotherUserRevokesAccessThenRefreshAndSendsNoLogout() async throws {
        // Arrange
        let fixture = try await Self.softLoggedOut()
        Self.scriptOAuth(fixture.sender, whoami: try Self.owner("@bob:example.org"))
        let flows = await Self.flows(fixture, browser: Self.oauthBrowser())
        let row = try await fixture.custody.registryRow(fixture.registry)
        let metadata = try Self.metadata()

        // Act
        let failure = await Self.failure { () async throws(ReauthFailure) -> ReauthOutcome in
            try await flows.reauthenticate(
                row, with: .oauth(metadata), keys: Self.identityKeys, refresher: fixture.refresher, registry: fixture.registry)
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
        let row = try await fixture.custody.registryRow(fixture.registry)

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

    /// An OAuth re-authentication whose continuity query fails leaves the account soft logged out and revokes
    /// the new tokens, so trying again does not leave a second live pair behind.
    @Test func oauthReauthWhoseContinuityQueryFailsRevokesTheNewTokens() async throws {
        // Arrange
        let fixture = try await Self.softLoggedOut()
        Self.scriptOAuth(fixture.sender, whoami: try Self.owner())
        fixture.sender.script(.queryKeys, .failure(.serverUnavailable(status: 503)))
        let flows = await Self.flows(fixture, browser: Self.oauthBrowser())
        let row = try await fixture.custody.registryRow(fixture.registry)
        let metadata = try Self.metadata()

        // Act
        let failure = await Self.failure { () async throws(ReauthFailure) -> ReauthOutcome in
            try await flows.reauthenticate(
                row, with: .oauth(metadata), keys: Self.identityKeys, refresher: fixture.refresher, registry: fixture.registry)
        }
        let stage = try await fixture.stage()
        await fixture.writer.release()

        // Assert
        #expect(failure == .continuityUnchecked(.serverUnavailable(status: 503)))
        #expect(stage == row.stage)
        #expect(fixture.sender.sessionEndings == (try Self.revocations()))
    }

    /// An OAuth re-authentication that passes the continuity check but whose pair the store cannot take (the
    /// owner's writer was released, so the refresher's write is fenced) revokes the new tokens.
    @Test func oauthReauthWhoseStoreAdoptFailsRevokesTheNewTokens() async throws {
        // Arrange
        let fixture = try await Self.softLoggedOut()
        Self.scriptOAuth(fixture.sender, whoami: try Self.owner())
        fixture.sender.script(.queryKeys, .value(try Self.keys(device: "ALICEDEVICE", curve: "curve-key")))
        let flows = await Self.flows(fixture, browser: Self.oauthBrowser())
        let row = try await fixture.custody.registryRow(fixture.registry)
        let metadata = try Self.metadata()
        await fixture.writer.release()

        // Act
        let failure = await Self.failure { () async throws(ReauthFailure) -> ReauthOutcome in
            try await flows.reauthenticate(
                row, with: .oauth(metadata), keys: Self.identityKeys, refresher: fixture.refresher, registry: fixture.registry)
        }
        let stage = try await fixture.stage()

        // Assert
        guard case .store = failure else {
            Issue.record("the re-authentication ended with \(String(describing: failure)), not a store failure")
            return
        }
        #expect(stage == row.stage)
        #expect(fixture.sender.sessionEndings == (try Self.revocations()))
    }

    /// An OAuth re-authentication whose server grants a device other than the account's revokes the tokens of
    /// that device before reporting the mismatch; nothing else is sent with them.
    @Test func oauthReauthGrantingAnotherDeviceRevokesTheIssuedTokens() async throws {
        // Arrange
        let fixture = try await Self.softLoggedOut()
        Self.scriptOAuth(fixture.sender, whoami: try Self.owner(on: "OTHERDEVICE"))
        let flows = await Self.flows(fixture, browser: Self.oauthBrowser())
        let row = try await fixture.custody.registryRow(fixture.registry)
        let metadata = try Self.metadata()

        // Act
        let failure = await Self.failure { () async throws(ReauthFailure) -> ReauthOutcome in
            try await flows.reauthenticate(
                row, with: .oauth(metadata), keys: Self.identityKeys, refresher: fixture.refresher, registry: fixture.registry)
        }
        let stage = try await fixture.stage()
        await fixture.writer.release()

        // Assert
        #expect(failure == .oauth(.deviceMismatch(requested: try DeviceId("ALICEDEVICE"), granted: try DeviceId("OTHERDEVICE"))))
        #expect(stage == row.stage)
        #expect(fixture.sender.requests(.queryKeys).isEmpty)
        #expect(fixture.sender.sessionEndings == (try Self.revocations()))
    }

    /// An OAuth re-authentication whose `whoami` fails cannot learn whose tokens it holds, so it revokes them
    /// before reporting the failure.
    @Test func oauthReauthWhoseIdentityCheckFailsRevokesTheIssuedTokens() async throws {
        // Arrange
        let fixture = try await Self.softLoggedOut()
        Self.scriptOAuth(fixture.sender, whoami: .failure(.serverUnavailable(status: 503)))
        let flows = await Self.flows(fixture, browser: Self.oauthBrowser())
        let row = try await fixture.custody.registryRow(fixture.registry)
        let metadata = try Self.metadata()

        // Act
        let failure = await Self.failure { () async throws(ReauthFailure) -> ReauthOutcome in
            try await flows.reauthenticate(
                row, with: .oauth(metadata), keys: Self.identityKeys, refresher: fixture.refresher, registry: fixture.registry)
        }
        let stage = try await fixture.stage()
        await fixture.writer.release()

        // Assert
        #expect(failure == .oauth(.identity(.serverUnavailable(status: 503))))
        #expect(stage == row.stage)
        #expect(fixture.sender.sessionEndings == (try Self.revocations()))
    }

    /// Scripts an OAuth re-authentication: the client registration (`client-1`), the code exchange issuing
    /// `access-new` and `refresh-new`, `whoami` answering `whoami`, and revocation answers.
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

    /// A browser that completes every authorisation with its own `state` and code `code-1`.
    @MainActor private static func oauthBrowser() -> ScriptedBrowser {
        ScriptedBrowser { request, _ in
            let state = ScriptedBrowser.query("state", of: request.url) ?? ""
            return .success(.callback(URL(string: "app.fabric.mac:/oauth/callback?state=\(state)&code=code-1")!))
        }
    }

    /// The authorisation server of the OAuth tests, with registration and a revocation endpoint.
    private static func metadata() throws -> AuthServerMetadata {
        AuthServerMetadata(
            issuer: "https://auth.example.org/", authorizationEndpoint: try EndpointURL("https://auth.example.org/authorize"),
            tokenEndpoint: try EndpointURL("https://auth.example.org/token"),
            revocationEndpoint: try EndpointURL("https://auth.example.org/revoke"),
            registrationEndpoint: try EndpointURL("https://auth.example.org/register"))
    }

    /// The requests that end the new OAuth session: the access token's revocation, then the refresh token's, with
    /// `client-1` at the metadata's revocation endpoint, sent anonymously for the account's homeserver.
    private static func revocations() throws -> [RequestShape] {
        let endpoint = try EndpointURL("https://auth.example.org/revoke")
        let homeserver = try HomeserverURL(validating: "https://example.org")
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

    /// A fixture whose account the server soft-logged out through a refused refresh.
    private static func softLoggedOut() async throws -> RefresherFixture {
        let fixture = try await RefresherFixture.make()
        fixture.sender.script(.refresh, .failure(.rejected(.unknownToken(.soft), status: 401)))
        _ = await fixture.refresher.refresh(after: .initial)
        return fixture
    }

    /// The executor over the fixture's sender, presenting `browser`.
    private static func flows(_ fixture: RefresherFixture, browser: ScriptedBrowser) -> SignInFlows {
        SignInFlows(
            sender: fixture.sender, authenticator: browser, channel: .release, estimate: fixture.estimate,
            time: fixture.clock.timeSource)
    }

    /// A browser no session can use: the password tests never present one.
    @MainActor private static func unusableBrowser() -> ScriptedBrowser {
        ScriptedBrowser { _, _ in .failure(.presentationUnavailable) }
    }

    /// The store's identity keys.
    private static let identityKeys = DeviceIdentityKeys(ed25519: "ed-key", curve25519: "curve-key")

    /// A login answer for `device`.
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
