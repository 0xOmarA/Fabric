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

/// Same-device re-authentication of a soft-logged-out account and its continuity check (EI 1.11, A5), over the
/// refresher's fixed-key store and the fixture's manual clock. Weaker oracle: the server answers are scripted; the
/// integration suite re-authenticates against tuwunel.
@Suite(.scratchDirectory)
struct ReauthenticationContinuityTests {
    /// A re-login naming the account's device whose `/keys/query` lists the same identity keys stores the new pair as
    /// the next generation with `refresh_state` idle, makes the account `active` again and logs nothing out.
    @Test func aReloginWithTheSameIdentityKeysResumesAsTheNextGeneration() async throws {
        // Arrange
        let fixture = try await Self.softLoggedOut()
        fixture.sender.script(.login, try Self.login(device: "ALICEDEVICE"))
        fixture.sender.script(.queryKeys, .value(try Self.keys(device: "ALICEDEVICE", curve: "curve-key")))
        let flows = await Self.flows(fixture)
        let row = try await fixture.registryRow()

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
        #expect(stored.generation == (try CredentialGeneration(1)))
        #expect(stored.access == AccessToken("access-new"))
        #expect(stored.refreshState == .idle)
        #expect(fixture.sender.requests(.logout).isEmpty)
    }

    /// A device listed with another Curve25519 key fails the check: the new token is logged out, the account retires
    /// with `keysMissingAfterReauth`, and the stored tokens and their generation are untouched.
    @Test func aReloginListingAnotherCurveKeyRetiresTheStoreAndLogsTheNewTokenOut() async throws {
        // Arrange
        let fixture = try await Self.softLoggedOut()
        fixture.sender.script(.login, try Self.login(device: "ALICEDEVICE"))
        fixture.sender.script(.queryKeys, .value(try Self.keys(device: "ALICEDEVICE", curve: "another-key")))
        fixture.sender.script(.logout, .value(JSONObject()))
        let flows = await Self.flows(fixture)
        let row = try await fixture.registryRow()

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
        #expect(fixture.sender.requests(.logout).count == 1)
        guard case .provisional(let credential) = fixture.sender.requests(.logout).first?.scope else {
            Issue.record("the new token was not logged out")
            return
        }
        #expect(credential.token == AccessToken("access-new"))
    }

    /// A re-login that passes the continuity check records how the account signed in this time on its registry row, in
    /// the same compare-and-set that makes it `active` (DESIGN 3.24.2): a password over a row that signed in without
    /// one, single sign-on over a row that signed in with a password.
    @Test(arguments: [ReloginMethod.password, .singleSignOn])
    func aReloginRecordsHowTheAccountSignedInThisTime(_ method: ReloginMethod) async throws {
        // Arrange
        let fixture = try await Self.softLoggedOut()
        try await fixture.registry.recordSignIn(fixture.account, method.before)
        fixture.sender.script(.login, try Self.login(device: "ALICEDEVICE"))
        fixture.sender.script(.queryKeys, .value(try Self.keys(device: "ALICEDEVICE", curve: "curve-key")))
        let browser = await ScriptedBrowser { request, _ in
            var callback = URLComponents(string: ScriptedBrowser.query("redirectUrl", of: request.url) ?? "")
            let items = callback?.queryItems ?? []
            callback?.queryItems = items + [URLQueryItem(name: "loginToken", value: "sso-token")]
            return .success(.callback(callback?.url ?? URL(string: "\(Channel.tests.bundleIdentifier):/sso/callback")!))
        }
        let flows = SignInFlows(
            sender: fixture.sender, authenticator: browser, channel: .tests, estimate: fixture.estimate, time: fixture.time.timeSource)
        let row = try await fixture.registryRow()

        // Act
        let outcome = try await flows.reauthenticate(
            row, with: method.reauth, keys: Self.identityKeys, refresher: fixture.refresher, registry: fixture.registry)
        let after = try await fixture.registryRow()
        await fixture.writer.release()

        // Assert
        let body = try JSONDocument.parse(try #require(fixture.sender.requests(.login).first?.body)).root
        #expect(try body.decode(String.self, at: "type") == method.loginType)
        #expect(outcome == .resumed(try CredentialGeneration(1)))
        #expect(row.signIn == method.before)
        #expect(after.stage == .active)
        #expect(after.signIn == method.recorded)
        #expect(after.sequence.value == row.sequence.value + 1)
    }

    /// How a test signs in again.
    enum ReloginMethod: CustomTestStringConvertible {
        /// The account password.
        case password
        /// The homeserver's single sign-on, whose callback carries a login token.
        case singleSignOn

        /// The name the test runner shows.
        var testDescription: String {
            self == .password ? "password" : "single sign-on"
        }

        /// The re-authentication's method.
        var reauth: ReauthMethod {
            self == .password ? .password(Passphrase("secret")) : .sso(.homeserverChoice)
        }

        /// The `type` of the `POST /login` it sends.
        var loginType: String {
            self == .password ? "m.login.password" : "m.login.token"
        }

        /// The method the row held before: the other way.
        var before: SignInMethod {
            self == .password ? .withoutPassword : .password
        }

        /// The method the row records after.
        var recorded: SignInMethod {
            self == .password ? .password : .withoutPassword
        }
    }

    /// A fixture whose account the server soft-logged out through a refused refresh.
    private static func softLoggedOut() async throws -> RefresherFixture {
        let fixture = try await RefresherFixture.make()
        fixture.sender.script(.refresh, .failure(.rejected(.unknownToken(.soft), status: 401)))
        guard case .ended(.softLoggedOut) = await fixture.refresher.refresh(after: .initial) else {
            throw FixtureError.registrySetup
        }
        return fixture
    }

    /// The executor over the fixture's sender, estimate and clock.
    private static func flows(_ fixture: RefresherFixture) async -> SignInFlows {
        await SignInFlows(
            sender: fixture.sender, authenticator: ScriptedBrowser { _, _ in .failure(.presentationUnavailable) }, channel: .tests,
            estimate: fixture.estimate, time: fixture.time.timeSource)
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
