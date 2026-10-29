import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// Same-device re-authentication of a soft-logged-out account, its continuity check, and how it ends every session
/// it does not keep (EI 1.11, A5; CR-W4-12): with the API that issued it, `POST /logout` for a password login and
/// RFC 7009 revocation of the access and then the refresh token for an OAuth one, never the legacy logout for an
/// OAuth token. Weaker oracle: the server answers are scripted; `LegacyRenewalIntegrationTests` and
/// `CredentialRefreshIntegrationTests` re-authenticate against tuwunel.
@Suite(.scratchDirectory)
struct ReauthenticationEndingTests {
    /// A password re-login naming the account's device whose `/keys/query` lists the same identity keys stores the
    /// new pair as the next generation, idle, makes the account `active` again and ends no session.
    @Test func passwordReloginWithMatchingKeysResumesAsTheNextGeneration() async throws {
        // Arrange
        let fixture = try await Self.softLoggedOut()
        fixture.sender.script(.login, try Self.login(device: "ALICEDEVICE"))
        fixture.sender.script(.queryKeys, .value(try Self.keys(device: "ALICEDEVICE", curve: "curve-key")))
        let flows = await Self.flows(fixture, browser: Self.unusableBrowser())
        let row = try await fixture.custody.registryRow(fixture.registry)

        // Act
        let outcome = try await flows.reauthenticate(
            row, with: .password(Passphrase("secret")), keys: Self.identityKeys, refresher: fixture.refresher, registry: fixture.registry)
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
        #expect(fixture.sender.sessionEndings.isEmpty)
    }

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
        let row = try await fixture.custody.registryRow(fixture.registry)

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
        let row = try await fixture.custody.registryRow(fixture.registry)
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

    /// An OAuth re-authentication whose continuity query fails leaves the account soft logged out and revokes the
    /// new tokens, so trying again leaves no second live pair behind.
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
            try await flows.reauthenticate(row, with: .oauth(metadata), keys: Self.identityKeys, refresher: fixture.refresher, registry: fixture.registry)
        }
        let stage = try await fixture.stage()
        await fixture.writer.release()

        // Assert
        #expect(failure == .continuityUnchecked(.serverUnavailable(status: 503)))
        #expect(stage == row.stage)
        #expect(fixture.sender.sessionEndings == (try Self.revocations()))
    }

    /// An OAuth re-authentication that passes the continuity check but whose pair the store cannot take (the owner's
    /// writer was released, so the refresher's write is fenced) revokes the new tokens.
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
            try await flows.reauthenticate(row, with: .oauth(metadata), keys: Self.identityKeys, refresher: fixture.refresher, registry: fixture.registry)
        }
        let stage = try await fixture.stage()
        let storeFailed = if case .store = failure { true } else { false }

        // Assert
        #expect(storeFailed, "\(String(describing: failure))")
        #expect(stage == row.stage)
        #expect(fixture.sender.sessionEndings == (try Self.revocations()))
    }

    /// An OAuth re-authentication whose server grants a device other than the account's revokes that device's tokens
    /// before reporting the mismatch, and asks nothing else with them.
    @Test func oauthReauthGrantingAnotherDeviceRevokesTheIssuedTokens() async throws {
        // Arrange
        let fixture = try await Self.softLoggedOut()
        Self.scriptOAuth(fixture.sender, whoami: try Self.owner(on: "OTHERDEVICE"))
        let flows = await Self.flows(fixture, browser: Self.oauthBrowser())
        let row = try await fixture.custody.registryRow(fixture.registry)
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

    /// An OAuth re-authentication whose `whoami` fails cannot learn whose tokens it holds, so it revokes them before
    /// reporting the failure.
    @Test func oauthReauthWhoseIdentityCheckFailsRevokesTheIssuedTokens() async throws {
        // Arrange
        let fixture = try await Self.softLoggedOut()
        Self.scriptOAuth(fixture.sender, whoami: .failure(.serverUnavailable(status: 503)))
        let flows = await Self.flows(fixture, browser: Self.oauthBrowser())
        let row = try await fixture.custody.registryRow(fixture.registry)
        let metadata = try Self.metadata()

        // Act
        let failure = await Self.failure { () async throws(ReauthFailure) -> ReauthOutcome in
            try await flows.reauthenticate(row, with: .oauth(metadata), keys: Self.identityKeys, refresher: fixture.refresher, registry: fixture.registry)
        }
        let stage = try await fixture.stage()
        await fixture.writer.release()

        // Assert
        #expect(failure == .oauth(.identity(.serverUnavailable(status: 503))))
        #expect(stage == row.stage)
        #expect(fixture.sender.sessionEndings == (try Self.revocations()))
    }

    /// The homeserver of the fixture's account.
    private static let homeserver = try! HomeserverURL(validating: "https://example.org")

    /// A refresher fixture whose account the registry holds soft logged out, as a server-requested soft logout leaves it.
    private static func softLoggedOut() async throws -> RefresherFixture {
        let fixture = try await RefresherFixture.make()
        let active = try await fixture.custody.registryRow(fixture.registry)
        _ = try await fixture.registry.transition(fixture.custody.account, from: active.sequence, to: .softLoggedOut(.serverRequested))
        return fixture
    }

    /// The executor over the fixture's sender and clock, presenting `browser`.
    private static func flows(_ fixture: RefresherFixture, browser: ScriptedBrowser) async -> SignInFlows {
        SignInFlows(sender: fixture.sender, authenticator: browser, channel: .release, estimate: fixture.estimate, time: fixture.time.timeSource)
    }

    /// A browser no session can use: the password tests never present one.
    private static func unusableBrowser() async -> ScriptedBrowser {
        await ScriptedBrowser { _, _ in .failure(.presentationUnavailable) }
    }

    /// A browser that completes every authorisation with its own `state` and code `code-1`.
    private static func oauthBrowser() async -> ScriptedBrowser {
        await ScriptedBrowser { request, _ in
            let state = ScriptedBrowser.query("state", of: request.url) ?? ""
            return .success(.callback(URL(string: "app.fabric.mac:/oauth/callback?state=\(state)&code=code-1")!))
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
