import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import FabricWork
import Testing

/// Agent access's grants (agent access 4.3, AA-T19): the app's writer anchors every account's grant set; the reader
/// accepts a grant only when its account's anchor entry authenticates the rows and its body opens under its own
/// account's key with its own row's client, account and generation bound.
@Suite(.scratchDirectory)
struct GrantAnchorTests {
    /// An approval writes one grant per verified account, which the reader returns with its body, and posts
    /// `agentAccessChanged`.
    @Test func approvalGrantsTheVerifiedAccountsAndSignals() async throws {
        // Arrange
        let world = try await GrantWorld.make("approve")

        // Act
        try await world.approve(on: [GrantWorld.alice, GrantWorld.bob])
        let set = try await world.verified()

        // Assert
        #expect(set.grants[GrantWorld.claude.key]?.map(\.account) == [GrantWorld.alice, GrantWorld.bob])
        #expect(set.grant(of: GrantWorld.claude.key, on: GrantWorld.alice)?.body == GrantWorld.body())
        #expect(set.damaged.isEmpty)
        #expect(world.signals.posted == [.agentAccessChanged])
    }

    /// AA-T19 `grantBodiesAuthenticateOnlyUnderTheirAccountAndGeneration`: a body copied from another account's row, and
    /// one copied from another client's row, are ignored as damaged; a row whose generation was edited fails the anchor,
    /// so every grant is refused.
    @Test func grantBodiesAuthenticateOnlyUnderTheirAccountAndGeneration() async throws {
        // Arrange
        let copied = try await GrantWorld.make("copied")
        try await copied.approve(on: [GrantWorld.alice, GrantWorld.bob])
        let foreign = try await GrantWorld.make("foreign")
        try await foreign.approve(on: [GrantWorld.alice])
        try await foreign.approve(GrantWorld.script, on: [GrantWorld.alice], body: GrantWorld.body(classes: [.read, .converse, .membership]))
        let edited = try await GrantWorld.make("edited")
        try await edited.approve(on: [GrantWorld.alice, GrantWorld.bob])
        let client = GrantWorld.claude.key.bytes
        let alice = Array(GrantWorld.alice.rawValue.utf8)
        let bob = Array(GrantWorld.bob.rawValue.utf8)

        // Act
        let aliceBody = try await copied.raw().read { txn throws(StoreFailure) in try txn.query(GrantTableSave.rows, NoBindings()) }
            .first { $0.account == alice }?.body ?? []
        try await copied.raw().write { txn throws(StoreFailure) in try txn.execute(GrantRowEdit.body, .body(aliceBody, client, bob)) }
        let scriptBody = try await foreign.raw().read { txn throws(StoreFailure) in try txn.query(GrantTableSave.rows, NoBindings()) }
            .first { $0.client == GrantWorld.script.key.bytes }?.body ?? []
        try await foreign.raw().write { txn throws(StoreFailure) in try txn.execute(GrantRowEdit.body, .body(scriptBody, client, alice)) }
        let foreignSet = try await foreign.verified()
        try await edited.raw().write { txn throws(StoreFailure) in try txn.execute(GrantRowEdit.generation, .generation(9, client, bob)) }
        let copiedSet = try await copied.verified()
        await edited.grants.noteChanged()
        let editedReading = await edited.grants.current()

        // Assert
        #expect(copiedSet.grant(of: GrantWorld.claude.key, on: GrantWorld.bob) == nil)
        #expect(copiedSet.grant(of: GrantWorld.claude.key, on: GrantWorld.alice) != nil)
        #expect(copiedSet.damaged == [DamagedGrant(client: GrantWorld.claude.key, account: GrantWorld.bob)])
        #expect(foreignSet.grant(of: GrantWorld.claude.key, on: GrantWorld.alice) == nil)
        #expect(foreignSet.grant(of: GrantWorld.script.key, on: GrantWorld.alice) != nil)
        #expect(editedReading == .anchorUnverified(.mismatch(GrantWorld.bob)))
    }

    /// A replayed earlier grant set (a Read and Send grant written back after it was narrowed) and a wholesale restored
    /// older registry fail the anchor; restoring the anchor together with the rows is a consistent older state, accepted.
    @Test func replayedEarlierGrantRowsAreRefused() async throws {
        // Arrange
        let world = try await GrantWorld.make("replay")
        try await world.approve(on: [GrantWorld.alice])
        let saved = try await world.raw().read { txn throws(StoreFailure) in try txn.query(GrantTableSave.rows, NoBindings()) }
        let savedAnchor = await world.anchor.raw()
        let record = try #require(try await world.verified().clients[GrantWorld.claude.key])
        try await world.writer.setGrants(of: record, grants: [GrantWorld.alice: GrantWorld.body(.read, classes: [.read])])

        // Act
        try await world.raw().write { txn throws(StoreFailure) in
            try txn.execute(GrantTableRestore.clear, .none)
            for row in saved {
                try txn.execute(GrantTableRestore.insert, .row(row))
            }
        }
        await world.grants.noteChanged()
        let replayed = await world.grants.current()
        await world.anchor.replace(with: savedAnchor)
        let restoredTogether = try await world.verified()

        // Assert
        #expect(replayed == .anchorUnverified(.mismatch(GrantWorld.alice)))
        #expect(restoredTogether.grant(of: GrantWorld.claude.key, on: GrantWorld.alice)?.body.scope == .readAndSend)
    }

    /// A deleted anchor and an anchor re-created under a wrong key refuse every grant; with no grant rows and no anchor
    /// the module is simply empty.
    @Test func missingOrForeignAnchorRefusesEveryGrant() async throws {
        // Arrange
        let empty = try await GrantWorld.make("empty")
        let deleted = try await GrantWorld.make("deleted")
        try await deleted.approve(on: [GrantWorld.alice])
        let recreated = try await GrantWorld.make("recreated")
        try await recreated.approve(on: [GrantWorld.alice])
        let rows = try await recreated.registry.snapshot().grants
        let wrong = AccessKeyring(account: GrantWorld.alice, sealing: FixedSealing(read: .available(TestSealing.key(for: GrantWorld.alice, salt: 3))))
        let forged = try GrantSetDigest.mac(of: rows, keys: wrong)

        // Act
        let emptySet = try await empty.verified()
        await deleted.anchor.replace(with: nil)
        await deleted.grants.noteChanged()
        let deletedReading = await deleted.grants.current()
        await recreated.anchor.replace(with: GrantAnchorCodec.encode([GrantWorld.alice: GrantAnchorEntry(current: forged, next: nil)]))
        await recreated.grants.noteChanged()
        let recreatedReading = await recreated.grants.current()

        // Assert
        #expect(emptySet.grants.isEmpty)
        #expect(deletedReading == .anchorUnverified(.missing))
        #expect(recreatedReading == .anchorUnverified(.mismatch(GrantWorld.alice)))
        #expect(await deleted.grants.grant(of: GrantWorld.claude.key, on: GrantWorld.alice) == .anchorUnverified)
    }

    /// A write interrupted after its rows but before the promotion leaves the rows equal to `next`, which is accepted.
    @Test func rowsWrittenBeforeThePromotionAreAccepted() async throws {
        // Arrange
        let world = try await GrantWorld.make("unpromoted")
        let failing = PromotionFails(inner: world.anchor)
        let writer = AccessGrantWriter(registry: world.registry, anchor: failing, sealing: world.sealing, signals: world.signals)

        // Act
        let thrown = await #expect(throws: GrantWriteFailure.self) {
            try await writer.approve(try world.request(for: GrantWorld.claude, verifiedFor: [GrantWorld.alice]), grants: [GrantWorld.alice: GrantWorld.body()])
        }
        let set = try await world.verified()

        // Assert
        #expect(thrown == .anchor(.unavailable))
        #expect(set.grant(of: GrantWorld.claude.key, on: GrantWorld.alice) != nil)
    }

    /// A promotion a kill left undone is finished at launch (`repairAnchor`, C-18): the rows match `next`, which becomes
    /// `current`, and an account whose rows match its `current` already is left alone.
    @Test func aPromotionLeftUndoneIsFinishedAtLaunch() async throws {
        // Arrange
        let world = try await GrantWorld.make("repair")
        try await world.approve(on: [GrantWorld.bob])
        let unpromoted = AccessGrantWriter(
            registry: world.registry, anchor: PromotionFails(inner: world.anchor), sealing: world.sealing, signals: world.signals)
        _ = try? await unpromoted.approve(
            try world.request(for: GrantWorld.script, verifiedFor: [GrantWorld.alice]), grants: [GrantWorld.alice: GrantWorld.body()])
        let before = try await Self.entries(of: world.anchor)

        // Act
        let repaired = try await world.writer.repairAnchor()
        let after = try await Self.entries(of: world.anchor)
        let again = try await world.writer.repairAnchor()

        // Assert
        #expect(before[GrantWorld.alice]?.current == nil && before[GrantWorld.alice]?.next != nil)
        #expect(repaired == [GrantWorld.alice])
        #expect(after[GrantWorld.alice] == GrantAnchorEntry(current: before[GrantWorld.alice]?.next, next: nil))
        #expect(after[GrantWorld.bob] == before[GrantWorld.bob])
        #expect(again == [])
    }

    /// After a promotion left undone, the next write that is killed between its staging and its rows still leaves the
    /// rows anchored: the writer finishes the earlier promotion before it stages over `next`, so the reader accepts the
    /// grant as it was (C-18).
    @Test func aWriteKilledAfterAnUndonePromotionKeepsTheRowsAnchored() async throws {
        // Arrange
        let world = try await GrantWorld.make("half-promoted")
        let unpromoted = AccessGrantWriter(
            registry: world.registry, anchor: PromotionFails(inner: world.anchor), sealing: world.sealing, signals: world.signals)
        _ = try? await unpromoted.approve(
            try world.request(for: GrantWorld.claude, verifiedFor: [GrantWorld.alice]), grants: [GrantWorld.alice: GrantWorld.body()])
        let record = try #require(try await world.verified().clients[GrantWorld.claude.key])
        let killed = AccessGrantWriter(
            registry: world.registry, anchor: StagedThenKilled(inner: world.anchor), sealing: world.sealing, signals: world.signals)

        // Act
        let thrown = await #expect(throws: GrantWriteFailure.self) {
            try await killed.setGrants(of: record, grants: [GrantWorld.alice: GrantWorld.body(.read, classes: [.read])])
        }
        await world.grants.noteChanged()
        let reading = await world.grants.current()

        // Assert
        #expect(thrown == .anchor(.unavailable))
        guard case .verified(let set) = reading else {
            Issue.record("the grants are refused: \(reading)")
            return
        }
        #expect(set.grant(of: GrantWorld.claude.key, on: GrantWorld.alice)?.body == GrantWorld.body())
    }

    /// The anchor's entries.
    static func entries(of anchor: MemoryGrantAnchor) async throws -> [AccountKey: GrantAnchorEntry] {
        guard case .present(let entries) = try await anchor.contents() else {
            return [:]
        }
        return entries
    }

    /// Remove deletes the client's row and grants and drops its anchor entry; Don't Allow records the denial with no
    /// grant; both read as not granted.
    @Test func removalAndDenialLeaveNoGrant() async throws {
        // Arrange
        let world = try await GrantWorld.make("remove")
        try await world.approve(on: [GrantWorld.alice])
        try await world.approve(GrantWorld.script, on: [GrantWorld.alice])

        // Act
        try await world.writer.remove(GrantWorld.claude.key)
        try await world.writer.deny(try world.request(for: GrantWorld.script, verifiedFor: [GrantWorld.alice]))
        let set = try await world.verified()
        let anchor = try await world.anchor.contents()

        // Assert
        #expect(set.grants.isEmpty)
        #expect(set.clients[GrantWorld.claude.key] == nil)
        #expect(set.clients[GrantWorld.script.key]?.decision == .denied)
        #expect(anchor == .present([:]))
        #expect(await world.grants.grant(of: GrantWorld.script.key, on: GrantWorld.alice) == .notGranted)
    }

    /// Only the accounts whose request MAC verified are granted; with none, nothing is written.
    @Test func approvalGrantsOnlyVerifiedAccounts() async throws {
        // Arrange
        let world = try await GrantWorld.make("verified-only")
        let request = try world.request(for: GrantWorld.claude, verifiedFor: [GrantWorld.alice])

        // Act
        try await world.writer.approve(request, grants: [GrantWorld.alice: GrantWorld.body(), GrantWorld.bob: GrantWorld.body()])
        let set = try await world.verified()
        let refused = await #expect(throws: GrantWriteFailure.self) {
            try await world.writer.approve(request, grants: [GrantWorld.bob: GrantWorld.body()])
        }

        // Assert
        #expect(set.grants[GrantWorld.claude.key]?.map(\.account) == [GrantWorld.alice])
        #expect(refused == .nothingToApprove)
    }

    /// Turning agent access off turns every grant off and keeps the rows; a request reads the generation once and the
    /// module in full only when it moved.
    @Test func accessOffAndTheGenerationGateTheFullRead() async throws {
        // Arrange
        let world = try await GrantWorld.make("off")
        try await world.approve(on: [GrantWorld.alice])
        _ = await world.grants.current()
        let readsBefore = await world.grants.fullReads

        // Act
        for _ in 0..<5 {
            _ = await world.grants.current()
        }
        let readsUnchanged = await world.grants.fullReads
        try await DevicePreferences.open(world.paths, profile: .host, signals: world.signals).setAgentAccess(.off)
        let off = await world.grants.current()
        let journal = await world.grants.journal(for: GrantWorld.alice)

        // Assert
        #expect(readsUnchanged == readsBefore)
        #expect(off == .accessOff)
        #expect(journal == .off)
        #expect(try await world.registry.snapshot().grants.count == 1)
    }

    /// A reading that depends on something the module generation does not track is read again at the next request:
    /// an anchor unreadable while the Keychain is locked, and an account's key locked, each refuse only until they are
    /// readable again, with no write to the module in between.
    @Test func transientFailuresAreReadAgainAtTheNextRequest() async throws {
        // Arrange
        let world = try await GrantWorld.make("transient")
        try await world.approve(on: [GrantWorld.alice])
        await world.anchor.lock(true)
        await world.grants.noteChanged()
        let anchorLocked = await world.grants.current()
        await world.anchor.lock(false)

        // Act
        let anchorUnlocked = await world.grants.grant(of: GrantWorld.claude.key, on: GrantWorld.alice)
        world.sealing.lock(GrantWorld.alice, true)
        await world.grants.noteChanged()
        let keyLocked = await world.grants.grant(of: GrantWorld.claude.key, on: GrantWorld.alice)
        world.sealing.lock(GrantWorld.alice, false)
        let keyUnlocked = await world.grants.grant(of: GrantWorld.claude.key, on: GrantWorld.alice)

        // Assert
        #expect(anchorLocked == .anchorUnverified(.unreadable(.unavailable)))
        let granted = StepGrantLookup.granted(StepGrantView(scope: .readAndSend, consentedClasses: [.read, .converse], generation: 1))
        #expect(anchorUnlocked == granted)
        #expect(keyLocked == .notGranted)
        #expect(keyUnlocked == granted)
    }

    /// The arrival journal records for an account with a grant row and agent access on, and stops when the row goes.
    @Test func journalFollowsTheGrantRows() async throws {
        // Arrange
        let world = try await GrantWorld.make("journal")
        try await world.approve(on: [GrantWorld.alice])

        // Act
        let granted = await world.grants.journal(for: GrantWorld.alice)
        let other = await world.grants.journal(for: GrantWorld.bob)
        try await world.writer.remove(GrantWorld.claude.key)
        let removed = await world.grants.journal(for: GrantWorld.alice)

        // Assert
        #expect(granted == .recording)
        #expect(other == .off)
        #expect(removed == .off)
    }
}

/// An anchor whose promotion fails, as a crash between the rows and the promotion leaves it.
private struct PromotionFails: GrantAnchorWriting {
    /// The anchor written through.
    let inner: MemoryGrantAnchor

    /// The contents.
    func contents() async throws(GrantAnchorFailure) -> GrantAnchorContents {
        try await inner.contents()
    }

    /// Stages through.
    func stage(_ next: AccessMAC, for account: AccountKey) async throws(GrantAnchorFailure) {
        try await inner.stage(next, for: account)
    }

    /// Fails.
    func promote(_ account: AccountKey) async throws(GrantAnchorFailure) {
        throw .unavailable
    }

    /// Removes through.
    func remove(_ account: AccountKey) async throws(GrantAnchorFailure) {
        try await inner.remove(account)
    }

    /// Deletes through.
    func deleteAll() async throws(GrantAnchorFailure) {
        try await inner.deleteAll()
    }
}

/// An anchor whose staging is written and then the process dies, before the rows: the stage reaches the item, then the
/// write stops.
private struct StagedThenKilled: GrantAnchorWriting {
    /// The anchor written through.
    let inner: MemoryGrantAnchor

    /// The contents.
    func contents() async throws(GrantAnchorFailure) -> GrantAnchorContents {
        try await inner.contents()
    }

    /// Stages through, then stops the write.
    func stage(_ next: AccessMAC, for account: AccountKey) async throws(GrantAnchorFailure) {
        try await inner.stage(next, for: account)
        throw .unavailable
    }

    /// Promotes through.
    func promote(_ account: AccountKey) async throws(GrantAnchorFailure) {
        try await inner.promote(account)
    }

    /// Removes through.
    func remove(_ account: AccountKey) async throws(GrantAnchorFailure) {
        try await inner.remove(account)
    }

    /// Deletes through.
    func deleteAll() async throws(GrantAnchorFailure) {
        try await inner.deleteAll()
    }
}
