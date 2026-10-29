import FabricAPI
import FabricAccount
import FabricCore
import FabricNet
import FabricStore
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// Signing out an OAuth account against tuwunel's native OIDC server (EI 1.11, W5.3; RFC 7009, client-server API
/// "Token revocation"; CR-W4-12). L1: tuwunel decides whether each revoked token still works.
@Suite(.scratchDirectory)
struct OAuthSignOutIntegrationTests {
    /// The production journal (`RegistryJournalRunner`, over the real coordinator, on the test clock) ends the session
    /// at the issuer by revocation: the proxy sees two revocations at the persisted endpoint and no `POST /logout`,
    /// the old access token gets 401 from `whoami`, and the old refresh token meets `invalid_grant` at the token
    /// endpoint.
    @Test func oauthSignOutRevokesBothTokensAtTheIssuer() async throws {
        let tokens = TokenPolicy.shortLived(access: .seconds(3_600), refresh: .seconds(3_600), grace: .zero, expiredRefresh: .hardLogout)
        try await SessionFixture.with(tokens: tokens, suite: "a08-revoke", keychain: .writable) { fixture in
            // Arrange
            guard case .oauth(let session) = fixture.session.api, let endpoint = session.revocationEndpoint,
                case .issued(let refresh) = fixture.session.tokens.refresh
            else {
                Issue.record("tuwunel's sign-in gave no OAuth session with a revocation endpoint and a refresh token")
                return
            }
            let owner = try fixture.owner
            await owner.writer.release()
            let root = FabricPaths(root: fixture.store.paths.directory.deletingLastPathComponent().deletingLastPathComponent())
            let custody = StoreCustody(
                custodian: fixture.custodian, host: SessionHostDouble(), bindings: StoreBindingReader(profile: .host), root: root)
            let journal = RegistryJournalRunner(
                parts: JournalParts(
                    registry: fixture.registry, logouts: try await PendingServerLogouts.open(root, profile: .host), custodian: fixture.custodian,
                    planner: StoreServerLogoutPlanner(custody: custody, custodian: fixture.custodian, paths: root, profile: .host),
                    leases: FileWipeLeases(paths: root), notifications: NotificationRemovals(), sender: fixture.coordinator,
                    signals: CountingSignals(), paths: root, time: ManualTimeSource().timeSource, jitter: .none))
            _ = try await journal.beginLogout(fixture.account, consent: DestructiveConsent(confirming: .account(fixture.account)))
            let mark = try await fixture.logMark()
            let revocationPath = URLComponents(string: endpoint.text)?.path

            // Act
            let progress = await journal.resume(fixture.account)
            let posts = try await fixture.proxy.log(since: mark).filter { $0.method == "POST" }
            let whoami = try await HarnessHTTP(baseURL: fixture.instance.baseURL).send(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami"),
                bearer: fixture.session.tokens.access.revealForAuthorizationHeader())
            let renewal = await netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(
                    OAuthToken(endpoint: session.tokenEndpoint, request: OAuthTokenRequest(clientId: session.clientId, grant: .refreshToken(refresh))),
                    scope: .anonymous(fixture.homeserver), options: SendOptions(trace: .random())
                ).value
            }

            // Assert
            #expect(progress == .completed(.sessionEnded))
            #expect(posts.filter { $0.path == revocationPath }.count == 2)
            #expect(posts.filter { $0.path.hasSuffix("/logout") }.isEmpty)
            #expect(whoami.status == 401)
            #expect(renewal.networkFailure == .authentication(.refreshRejected))
        }
    }
}
