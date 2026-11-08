import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// The logout journal of EI 1.11 with the wipe lease, the notification removal and the coordinator as doubles: the
/// order of the wipe's sub-steps, the steps that wait, and what a reinstall resumes. The custodian's Keychain deadlines
/// run on the fixture's Keychain clock, which never moves here, so every Keychain step ends with the double's answer;
/// the journal's own backoff runs on the fixture's other clock.
@Suite(.scratchDirectory)
struct RegistryJournalStepTests {
    /// The wipe takes the lease the provider hands out (PN's `acquireForWipe`), removes the notifications while
    /// holding it and before the account directory leaves its place, and releases it afterwards; it never opens
    /// `owner.lock` itself: the test holds that lock exclusively through the journal's whole run (a second `flock` in
    /// the process would block or fail the wipe) and its holder record is untouched afterwards (R2-INTEGRITY-13,
    /// R3-NOTIFICATIONS-10). The journal then deletes both items, removes the row and logs the stored token out once.
    @Test func theWipeTakesTheProvidedLeaseRemovesNotificationsUnderItAndNeverOpensTheLockFile() async throws {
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
            .provisional(
                ProvisionalCredential(
                    homeserver: try HomeserverURL(validating: "https://example.org"), token: AccessToken(JournalFixture.token)))
        ])
    }

    /// A reinstall with Application Support deleted finds no registry row: the journal resumes nothing, sends no
    /// request and leaves the Keychain items a journal interrupted in `wipingLocal` had (the orphan items of EI 1.7)
    /// byte-identical (C66).
    @Test func aReinstallWithoutApplicationSupportResumesNothingAndKeepsTheOrphanItems() async throws {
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

    /// Only the confirmation dialog enters the journal: the agent's registry refuses the transition as the agent's,
    /// and the account stays `active` (EI 1.8). Only the registry is involved, so the scene has no account store.
    @Test func theAgentsRegistryRefusesToEnterTheJournalAndTheAccountStaysActive() async throws {
        // Arrange
        let scene = try await RegistryScene.make()
        let journal = scene.journal(registry: scene.agentRegistry)

        // Act
        let refusal = await #expect(throws: LogoutStartFailure.self) {
            try await journal.beginLogout(scene.account, consent: scene.consent)
        }

        // Assert
        guard case .registry(.forbidden(let change)) = refusal else {
            Issue.record("expected the registry to refuse, got \(String(describing: refusal))")
            return
        }
        #expect(change.from == .active)
        #expect(change.to == .loggingOut(.stoppingOwners))
        #expect(change.writer == .agent)
        #expect(try await scene.stage() == .active)
    }

    /// Another process's journal retires the directory after this journal found it present and before this journal's
    /// lease: the lease reports `alreadyWiped`, and the journal, instead of waiting for a lease it can never get, reads
    /// its step again and finishes as for a directory already gone. The notifications are removed with no lease out and
    /// no directory, the tombstone and the sealing-key item are deleted, the registry row is removed and the stored
    /// token is logged out once (C66).
    @Test func aWipeLeaseThatFindsTheDirectoryAlreadyRetiredFinishesTheJournal() async throws {
        // Arrange
        let fixture = try await JournalFixture.make()
        let journal = fixture.journal()
        _ = try await journal.beginLogout(fixture.account, consent: fixture.consent)
        let directory = fixture.directory
        let tombstone = LocalWipe(paths: fixture.custody.paths).tombstone(of: fixture.account)
        fixture.leases.findWiped { try FileManager.default.moveItem(at: directory, to: tombstone) }

        // Act
        let progress = await journal.resume(fixture.account)

        // Assert
        #expect(progress == .completed(.sessionEnded))
        #expect(fixture.events.recorded == [.leaseRefused, .notificationsRemoved(.free, .gone)])
        #expect(!FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: tombstone.path(percentEncoded: false)))
        #expect(fixture.keychain.value(of: fixture.custody.item) == nil)
        #expect(try await fixture.registry.account(fixture.account) == .confirmedAbsent)
        #expect(fixture.sender.requests(.logout).count == 1)
    }

    /// A keychain that cannot answer when the wipe deletes the sealing key (`-25244` in the agent) leaves the step at
    /// `wipingLocal` with the directory already gone; the next pass, with the keychain answering, deletes the key
    /// without taking the lease again (no store is left to own) and finishes the journal.
    @Test func anUnavailableSecretStoreAtTheSealingKeyDeletionLeavesWipingLocalAndTheNextPassFinishes() async throws {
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
        let directoryWhileWaiting = FileManager.default.fileExists(atPath: fixture.directory.path(percentEncoded: false))
        fixture.keychain.answerNormally()

        // Act
        let finished = await journal.resume(fixture.account)

        // Assert
        #expect(waiting == .waiting(.keychain(.wipingLocal, .interactionRequired)))
        #expect(stageWhileWaiting == .loggingOut(.wipingLocal))
        #expect(directoryWhileWaiting == false)
        #expect(finished == .completed(.sessionEnded))
        #expect(fixture.events.recorded.filter { $0 == .leaseAcquired }.count == 1)
        #expect(fixture.events.recorded.last == .notificationsRemoved(.free, .gone))
        #expect(fixture.keychain.value(of: fixture.custody.item) == nil)
    }

    /// A store whose sealing-key item is gone cannot give its tokens: the journal records that no server logout is
    /// possible, wipes locally, sends nothing and removes the account (EI 1.11 `keyMissing`).
    @Test func aStoreWithoutItsSealingKeyIsWipedLocallyAndNoLogoutIsSent() async throws {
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

    /// A token refreshed by an owner still finishing while `savingServerLogout` read the store is the one the server
    /// logout uses: under the wipe lease the credentials are read again and the pending item rewritten, so the one
    /// logout request carries the late token. The owner is the store's writer, which holds the store until it has
    /// written the refreshed token.
    @Test func aTokenRefreshedAfterSavingIsTheOneTheServerLogoutSends() async throws {
        // Arrange
        let open = try await JournalFixture.writing()
        let fixture = open.fixture
        let journal = fixture.journal()
        _ = try await journal.beginLogout(fixture.account, consent: fixture.consent)
        fixture.leases.refuse(with: .cancelled)
        _ = await journal.resume(fixture.account)
        try await CustodyFixture.storeCredentials(open.writer, token: "token-refreshed-late", generation: 1)
        await open.writer.release()
        fixture.leases.grant()

        // Act
        let progress = await journal.resume(fixture.account)

        // Assert
        #expect(progress == .completed(.sessionEnded))
        #expect(fixture.sender.requests(.logout).map(\.scope) == [
            .provisional(
                ProvisionalCredential(
                    homeserver: try HomeserverURL(validating: "https://example.org"), token: AccessToken("token-refreshed-late")))
        ])
    }

    /// The journal's run loop resumes a journal another process entered once that process announces the registry
    /// change: the loop is running and parked when the app (another process) confirms the logout, and once the
    /// announcement is delivered and the loop settled the row is gone, the directory deleted and one logout sent.
    @Test func theRunLoopDrivesAJournalAnotherProcessEnteredToTheEndOnceItIsAnnounced() async throws {
        // Arrange
        let fixture = try await JournalFixture.make()
        let relay = RelaySignals()
        let journal = fixture.journal(signals: relay)
        let app = fixture.journal()
        let loop = fixture.time.activity.root("test.journal.run") { await journal.run() }
        await fixture.time.settle()
        let stageBeforeTheLogout = try await fixture.stage()
        _ = try await app.beginLogout(fixture.account, consent: fixture.consent)

        // Act
        relay.announce(.accountsChanged)
        await fixture.time.settle()
        let row = try await fixture.registry.account(fixture.account)
        loop.cancel()
        await loop.value

        // Assert
        #expect(stageBeforeTheLogout == .active)
        #expect(row == .confirmedAbsent)
        #expect(fixture.sender.requests(.logout).count == 1)
        #expect(!FileManager.default.fileExists(atPath: fixture.directory.path(percentEncoded: false)))
    }
}
