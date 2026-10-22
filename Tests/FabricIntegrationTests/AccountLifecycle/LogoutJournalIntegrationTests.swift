import FabricAPI
import FabricAccount
import FabricCore
import FabricNet
import FabricStore
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The logout journal against tuwunel (EI 1.11; C66): local completion first and without the network, the
/// server logout last, and every step resumable. L1: tuwunel decides whether the device's token still works.
///
/// Serialized: the kill test arms process-wide crash points.
@Suite(.serialized, .scratchDirectory)
struct LogoutJournalIntegrationTests {
    /// With the network path down, the journal wipes everything local (store directory, caches, sealing key,
    /// notifications) and waits at `serverLogout` with the pending-logout item; nothing reaches the server and
    /// the token still works. Once the path is back the server logout goes out, tuwunel rejects the token, and the
    /// item and both registry rows are gone.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(2)))
    func logoutWithoutNetworkWipesLocallyThenLogsOutServer() async throws {
        try await LogoutScenario.with { scenario in
            // Arrange
            let device = try await scenario.signIn("offline")
            try await scenario.observe(.pathUnsatisfied)
            let journal = scenario.journal()
            _ = try await journal.beginLogout(device.account, consent: scenario.consent(device))
            async let finished = journal.resume(device.account)
            try await eventually("the local wipe finishes while offline", timeout: .seconds(30)) {
                let remains = try await scenario.remains(of: device)
                return remains.registryRow && !remains.directory && !remains.sealingKey
            }
            let offline = try await scenario.remains(of: device)
            let stageOffline = try await scenario.registry.account(device.account)
            let acceptedOffline = try await scenario.tokenAccepted(device)
            let requestsOffline = try await scenario.logoutRequests()

            // Act
            try await scenario.observe(.pathSatisfied(PrimaryInterface(name: "en0")))
            let progress = await finished

            // Assert
            guard case .found(let row) = stageOffline else {
                Issue.record("the account row was gone while offline")
                return
            }
            #expect(row.stage == .loggingOut(.serverLogout))
            #expect(
                offline
                    == LocalRemains(
                        directory: false, tombstone: false, caches: false, sealingKey: false, pendingItem: true, registryRow: true,
                        pendingRow: true))
            #expect(scenario.removals.accounts == [device.account])
            #expect(acceptedOffline)
            #expect(requestsOffline == 0)
            #expect(progress == .completed(.sessionEnded))
            #expect(try await scenario.tokenAccepted(device) == false)
            #expect(try await scenario.remains(of: device) == .nothing)
        }
    }

    /// A kill at each point of the journal (a failing crash point abandons the drive, as SIGKILL would: every
    /// effect up to the point stays, nothing after it happens) is followed by a fresh journal in a new process
    /// that resumes the same step and completes it: nothing local remains, tuwunel rejects the token, and the
    /// account's notifications were removed. Single-process variant: the system variant that kills the host
    /// process is W11.6's (EI 4.3).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func killAtEachLogoutStepCompletesWipe() async throws {
        try await LogoutScenario.with { scenario in
            // Arrange
            var devices: [LogoutCrashPoint: SignedInDevice] = [:]
            for point in LogoutCrashPoint.allCases {
                devices[point] = try await scenario.signIn("kill-\(point.rawValue.lowercased())")
            }

            // Act
            var interruptions: [LogoutCrashPoint: JournalProgress] = [:]
            var completions: [LogoutCrashPoint: JournalProgress] = [:]
            for point in LogoutCrashPoint.allCases {
                guard let device = devices[point] else { continue }
                let killed = scenario.journal()
                _ = try await killed.beginLogout(device.account, consent: scenario.consent(device))
                CrashPoints.arm(.failing(point.point.name))
                interruptions[point] = await killed.resume(device.account)
                CrashPoints.disarm(name: point.point.name)
                completions[point] = await scenario.journal().resume(device.account)
            }

            // Assert
            for point in LogoutCrashPoint.allCases {
                guard let device = devices[point] else {
                    Issue.record("no device for \(point)")
                    continue
                }
                #expect(interruptions[point] == .interrupted(point), "\(point)")
                #expect(completions[point] == .completed(.sessionEnded), "\(point)")
                #expect(try await scenario.remains(of: device) == .nothing, "\(point)")
                #expect(try await scenario.tokenAccepted(device) == false, "\(point)")
                #expect(scenario.removals.accounts.contains(device.account), "\(point)")
            }
        }
    }

    /// Signing out an OAuth account (the production journal, `RegistryJournalRunner`, over the real coordinator)
    /// ends the session at the issuer by RFC 7009 revocation: the proxy sees two revocations at the persisted
    /// endpoint and no `POST /logout`, the old access token gets 401 from `whoami`, and the old refresh token
    /// meets `invalid_grant` at the token endpoint. L1: tuwunel's native OIDC server decides both.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(2)))
    func oauthSignOutRevokesBothTokensAtTheIssuer() async throws {
        let tokens = TokenPolicy.shortLived(access: .seconds(3_600), refresh: .seconds(3_600), grace: .zero, expiredRefresh: .hardLogout)
        try await SessionFixture.with(tokens: tokens, suite: "w53-revoke", keychain: .writable) { fixture in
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
                    signals: CountingSignals(), paths: root, time: .system, jitter: .none))
            _ = try await journal.beginLogout(fixture.account, consent: DestructiveConsent(confirming: .account(fixture.account)))
            let mark = try await fixture.logMark()

            // Act
            let progress = await journal.resume(fixture.account)

            // Assert
            let posts = try await fixture.proxy.finishedLog(since: mark) { $0.method == "POST" }
            let whoami = try await HarnessHTTP(baseURL: fixture.instance.baseURL).send(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami"),
                bearer: fixture.session.tokens.access.revealForAuthorizationHeader())
            let renewal = await netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(
                    OAuthToken(endpoint: session.tokenEndpoint, request: OAuthTokenRequest(clientId: session.clientId, grant: .refreshToken(refresh))),
                    scope: .anonymous(fixture.homeserver), options: SendOptions(trace: .random())
                ).value
            }
            let revocationPath = URLComponents(string: endpoint.text)?.path
            #expect(progress == .completed(.sessionEnded))
            #expect(posts.filter { $0.path == revocationPath }.map(\.status) == [200, 200])
            #expect(posts.filter { $0.path.hasSuffix("/logout") }.isEmpty)
            #expect(whoami.status == 401)
            #expect(renewal.networkFailure == .authentication(.refreshRejected))
        }
    }
}
