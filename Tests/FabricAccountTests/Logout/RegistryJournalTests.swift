import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The logout journal of EI 1.11 with the wipe lease, the notification removal and the coordinator as doubles:
/// the order of the wipe's sub-steps, the steps that wait, and what a reinstall resumes.
@Suite(.scratchDirectory)
struct RegistryJournalTests {
    /// The wipe takes the lease the provider hands out (PN's `acquireForWipe`), removes the notifications while
    /// holding it and before the account directory leaves its place, and releases it afterwards; it never opens
    /// `owner.lock` itself: the test holds that lock exclusively through the journal's whole run (a second
    /// `flock` in the process would block or fail the wipe) and its holder record is untouched afterwards
    /// (R2-INTEGRITY-13, R3-NOTIFICATIONS-10).
    @Test(.timeLimit(.minutes(1)))
    func wipeStepUsesProvidedLeaseAndNeverOpensTheLockFile() async throws {
        // Arrange
        let fixture = try await JournalFixture.make()
        let lock = try HeldLockFile(fixture.custody.store.paths.ownerLock, record: "held by this process's owner")
        let journal = fixture.journal()
        _ = try await journal.beginLogout(fixture.account, consent: fixture.consent)

        // Act
        let progress = await journal.resume(fixture.account)

        // Assert
        #expect(progress == .completed(.sessionEnded))
        #expect(fixture.events.recorded == [.leaseAcquired, .notificationsRemoved(.held, .present), .leaseReleased])
        #expect(try lock.contents() == "held by this process's owner")
        #expect(!FileManager.default.fileExists(atPath: fixture.directory.path(percentEncoded: false)))
        #expect(fixture.keychain.value(of: fixture.custody.item) == nil)
        #expect(fixture.keychain.value(of: fixture.pendingItem) == nil)
        #expect(try await fixture.registry.account(fixture.account) == .confirmedAbsent)
        #expect(fixture.sender.requests(.logout).map(\.scope) == [
            .provisional(ProvisionalCredential(homeserver: try HomeserverURL(validating: "https://example.org"), token: AccessToken(JournalFixture.token)))
        ])
    }

    /// A reinstall with Application Support deleted finds no registry row: the journal resumes nothing, sends no
    /// request and leaves the Keychain items a journal interrupted in `wipingLocal` had (the orphan items of EI
    /// 1.7) byte-identical (C66).
    @Test func reinstallWithoutAppSupportResumesNothing() async throws {
        // Arrange
        let fixture = try await JournalFixture.make()
        fixture.leases.refuse(with: .cancelled)
        let interrupted = fixture.journal()
        _ = try await interrupted.beginLogout(fixture.account, consent: fixture.consent)
        let stopped = await interrupted.resume(fixture.account)
        let sealingBefore = fixture.keychain.value(of: fixture.custody.item)
        let pendingBefore = fixture.keychain.value(of: fixture.pendingItem)
        try FileManager.default.removeItem(at: fixture.custody.paths.root)
        let registry = try await AccountRegistry.open(fixture.custody.paths, writer: .app, profile: .host, signals: fixture.signals)
        let logouts = try await PendingServerLogouts.open(fixture.custody.paths, profile: .host)
        let sender = ScriptedSender()
        let reinstalled = fixture.journal(registry: registry, logouts: logouts, sender: sender)

        // Act
        let outcomes = await reinstalled.pass()

        // Assert
        #expect(stopped == .waiting(.lease(.cancelled)))
        #expect(outcomes.isEmpty)
        #expect(sender.requests.isEmpty)
        #expect(try await registry.accounts().isEmpty)
        #expect(sealingBefore != nil)
        #expect(pendingBefore != nil)
        #expect(fixture.keychain.value(of: fixture.custody.item) == sealingBefore)
        #expect(fixture.keychain.value(of: fixture.pendingItem) == pendingBefore)
    }

    /// Only the confirmation dialog enters the journal: the agent's registry refuses the transition and nothing
    /// changes (EI 1.8).
    @Test func agentCannotEnterTheJournal() async throws {
        // Arrange
        let fixture = try await JournalFixture.make()
        let agentRegistry = try await fixture.custody.activeRegistry(as: .agent, signals: fixture.signals)
        let journal = fixture.journal(registry: agentRegistry)

        // Act
        let refusal = await #expect(throws: LogoutStartFailure.self) {
            try await journal.beginLogout(fixture.account, consent: fixture.consent)
        }

        // Assert
        guard case .registry(.forbidden(let change)) = refusal else {
            Issue.record("expected the registry to refuse, got \(String(describing: refusal))")
            return
        }
        #expect(change.to == .loggingOut(.stoppingOwners))
        #expect(change.writer == .agent)
        #expect(try await fixture.stage() == .active)
    }

    /// A keychain that cannot answer when the wipe deletes the sealing key (`-25244` in the agent) leaves the
    /// step at `wipingLocal` with the directory already gone; the next pass, with the keychain answering, deletes
    /// the key without taking the lease again (no store is left to own) and finishes the journal.
    @Test func unavailableSecretStoreInWipeLeavesTheStepAndTheNextPassFinishes() async throws {
        // Arrange
        let fixture = try await JournalFixture.make()
        let journal = fixture.journal()
        _ = try await journal.beginLogout(fixture.account, consent: fixture.consent)
        fixture.leases.refuse(with: .cancelled)
        _ = await journal.resume(fixture.account)
        fixture.leases.grant()
        fixture.keychain.failEveryCall(with: .interactionNotAllowed)
        let waiting = await journal.resume(fixture.account)
        let stageWhileWaiting = try await fixture.stage()
        fixture.keychain.answerNormally()

        // Act
        let finished = await journal.resume(fixture.account)

        // Assert
        #expect(waiting == .waiting(.keychain(.wipingLocal, .interactionRequired)))
        #expect(stageWhileWaiting == .loggingOut(.wipingLocal))
        #expect(finished == .completed(.sessionEnded))
        #expect(fixture.events.recorded.filter { $0 == .leaseAcquired }.count == 1)
        #expect(fixture.events.recorded.last == .notificationsRemoved(.free, .gone))
        #expect(fixture.keychain.value(of: fixture.custody.item) == nil)
    }

    /// The server logout runs last and waits out the central policy's backoff on transient failures: a 503
    /// counts one attempt in the registry, the retry after the `mustSucceed` delay ends the session, and only
    /// then are the item and both rows removed.
    @Test(.timeLimit(.minutes(1)))
    func serverLogoutRetriesAfterBackoffAndThenCompletes() async throws {
        // Arrange
        let fixture = try await JournalFixture.make()
        let sender = ScriptedSender()
        sender.script(.logout, .failure(.serverUnavailable(status: 503)))
        sender.script(.logout, .value(JSONObject()))
        let journal = fixture.journal(sender: sender)
        _ = try await journal.beginLogout(fixture.account, consent: fixture.consent)
        async let progress = journal.resume(fixture.account)
        while fixture.clock.sleeperCount < 1 {
            await Task.yield()
        }
        let owedWhileWaiting = try await fixture.logouts.lookup(fixture.account)

        // Act
        fixture.clock.advance(by: .seconds(2))

        // Assert
        #expect(await progress == .completed(.sessionEnded))
        guard case .owed(let owed) = owedWhileWaiting else {
            Issue.record("no server logout was owed while the retry waited")
            return
        }
        #expect(owed.attempts == 1)
        #expect(owed.lastFailure == .failed(.serverTransient))
        #expect(sender.requests(.logout).count == 2)
        #expect(try await fixture.logouts.lookup(fixture.account) == .noneOwed)
        #expect(fixture.keychain.value(of: fixture.pendingItem) == nil)
    }

    /// An OAuth session's server logout is its tokens' revocation, retried by the journal: the access token's
    /// revocation meets a 503, which counts one attempt; after the `mustSucceed` delay the access token and then
    /// the refresh token are revoked with the stored client ID, the step completes once, and no `POST /logout`
    /// is ever sent. A journal that never waits (one that sends no revocation) fails at the time limit, which
    /// ends the wait for the backoff.
    @Test(.timeLimit(.minutes(1)))
    func oauthRevokeTransientFailureIsRetriedByTheJournal() async throws {
        // Arrange
        let fixture = try await JournalFixture.make(credentials: .oauth)
        let sender = ScriptedSender()
        sender.script(.oauthRevoke, .failure(.serverUnavailable(status: 503)))
        sender.script(.oauthRevoke, .value(EmptyResponse()), times: 2)
        let journal = fixture.journal(sender: sender)
        _ = try await journal.beginLogout(fixture.account, consent: fixture.consent)
        async let progress = journal.resume(fixture.account)
        while fixture.clock.sleeperCount < 1, !Task.isCancelled {
            await Task.yield()
        }
        let owedWhileWaiting = try await fixture.logouts.lookup(fixture.account)

        // Act
        fixture.clock.advance(by: .seconds(2))

        // Assert
        #expect(await progress == .completed(.sessionEnded))
        guard case .owed(let owed) = owedWhileWaiting else {
            Issue.record("no server logout was owed while the retry waited")
            return
        }
        #expect(owed.attempts == 1)
        #expect(owed.lastFailure == .failed(.serverTransient))
        let homeserver = try HomeserverURL(validating: "https://example.org")
        let endpoint = try #require(JournalFixture.oauthSession.revocationEndpoint)
        let access = RequestShape.revocation(
            of: JournalFixture.token, hint: "access_token", clientId: "client-1", at: endpoint, for: homeserver)
        let refresh = RequestShape.revocation(
            of: JournalFixture.oauthRefresh, hint: "refresh_token", clientId: "client-1", at: endpoint, for: homeserver)
        #expect(sender.sessionEndings == [access, access, refresh])
        #expect(try await fixture.logouts.lookup(fixture.account) == .noneOwed)
        #expect(fixture.keychain.value(of: fixture.pendingItem) == nil)
    }

    /// A store whose sealing-key item is gone cannot give its tokens: the journal records that no server logout
    /// is possible, wipes locally, sends nothing and removes the account (EI 1.11 `keyMissing`).
    @Test func missingSealingKeyWipesLocallyWithoutServerLogout() async throws {
        // Arrange
        let fixture = try await JournalFixture.make()
        fixture.keychain.removeBehindTheBack(fixture.custody.item)
        let journal = fixture.journal()
        _ = try await journal.beginLogout(fixture.account, consent: fixture.consent)

        // Act
        let progress = await journal.resume(fixture.account)

        // Assert
        #expect(progress == .completed(.notPossible))
        #expect(fixture.sender.requests.isEmpty)
        #expect(fixture.keychain.value(of: fixture.pendingItem) == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.directory.path(percentEncoded: false)))
        #expect(try await fixture.registry.account(fixture.account) == .confirmedAbsent)
    }

    /// A token refreshed by an owner still finishing while `savingServerLogout` read the store is the one the
    /// server logout uses: under the wipe lease the credentials are read again and the pending item rewritten.
    @Test func credentialsChangedAfterSavingAreRewrittenUnderTheLease() async throws {
        // Arrange
        let fixture = try await JournalFixture.make()
        let journal = fixture.journal()
        _ = try await journal.beginLogout(fixture.account, consent: fixture.consent)
        fixture.leases.refuse(with: .cancelled)
        _ = await journal.resume(fixture.account)
        let writer = try await fixture.custody.writer()
        try await CustodyFixture.storeCredentials(writer, token: "token-refreshed-late", generation: 1)
        await writer.release()
        fixture.leases.grant()

        // Act
        let progress = await journal.resume(fixture.account)

        // Assert
        #expect(progress == .completed(.sessionEnded))
        #expect(fixture.sender.requests(.logout).map(\.scope) == [
            .provisional(ProvisionalCredential(homeserver: try HomeserverURL(validating: "https://example.org"), token: AccessToken("token-refreshed-late")))
        ])
    }

    /// The journal's run loop resumes a journal another process entered once that process announces the registry
    /// change: the app confirms the logout in its own process, the running journal (here as in the agent) drives
    /// every step to the end.
    @Test(.timeLimit(.minutes(1)))
    func runLoopResumesAJournalAnotherProcessAnnounces() async throws {
        // Arrange
        let fixture = try await JournalFixture.make()
        let relay = RelaySignals()
        let journal = fixture.journal(signals: relay)
        let app = fixture.journal()

        // Act
        let gone = await withTaskGroup(of: Void.self) { group -> Bool in
            group.addTask { await journal.run() }
            _ = try? await app.beginLogout(fixture.account, consent: fixture.consent)
            relay.announce(.accountsChanged)
            for await _ in relay.posts where (try? await fixture.registry.account(fixture.account)) == .confirmedAbsent {
                group.cancelAll()
                return true
            }
            return false
        }

        // Assert
        #expect(gone)
        #expect(fixture.sender.requests(.logout).count == 1)
        #expect(!FileManager.default.fileExists(atPath: fixture.directory.path(percentEncoded: false)))
    }
}
