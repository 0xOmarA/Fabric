import FabricTestScratchTesting
import Testing

/// The soaks of BB-A4's system variant and of C10 (backbone 2.2, 2.4, 11; EI 1.2 E2, 1.16; C10, C18, C25): the rounds of
/// `CrashAtomicitySystemTests`, 1,200 and 1,000 of them. A round starts two `FabricHost` processes, so these take hours
/// and are a Long suite: `scripts/test.sh long` runs them, while the system suite runs the same rounds a few times at
/// every point (CR-W10-8).
@Suite(.serialized, .scratchDirectory)
struct CrashAtomicityLongTests {
    /// BB-A4 (system variant, soak): 200 rounds at each of `sync.afterParse`, `e2ee.afterToDevice(k)`,
    /// `sync.afterSegment(k)`, `sync.afterStatePart(k)`, `sync.beforeCommit` and `sync.afterCommitBeforePublish`
    /// (`CrashFixture.syncBatchRounds`). Every message decrypts and is placed exactly once, and each is presented exactly
    /// once (one add in the shared center; one added again after a kill is the stale-add rule's silent add, PN 1.8.3, so
    /// no message alerts twice). The stored position is the one the next host continues from, so a position ahead of its
    /// effects would lose messages and one behind them would place them twice; both are what the counts catch.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(300)))
    func syncBatchIsAtomicAtEveryCrashPoint() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let fixture = try await CrashFixture.start(scenario, prefix: "atomic", rotation: .roomDefault)

            // Act
            let run = try await fixture.syncBatchRounds(perPoint: 200)

            // Assert
            #expect(run.diedAtEvery(CrashFixture.syncBatchPoints), "crashes per point: \(run.crashes)")
            #expect(run.outcome.missing.isEmpty)
            #expect(run.outcome.duplicatePlacements.isEmpty)
            #expect(run.outcome.presentations.allSatisfy { $0 == 1 }, "adds per placed event: \(run.outcome.presentations), crashes per point: \(run.crashes)")
            #expect(run.outcome.alertCounts.allSatisfy { $0 <= 1 })
        }
    }

    /// C10 (soak): 1,000 rounds of `CrashFixture.effectsRounds`, each killing at a point drawn from the seeded generator
    /// among EI's ingest, Olm, share and key-upload points and the send path, the account writing in a second room
    /// whose every message of the account starts a new Megolm session. Every point killed a host; every nio message is decrypted and placed once
    /// (position equals applied effects) and presented once, nio decrypts every one of the account's messages exactly
    /// once (Olm and Megolm agree with nio, no event went out without its keys), no key share is left owing its
    /// to-device request and no send intent is left live.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(300)))
    func cryptoEffectsAndPositionAtomicAtEveryKillPoint() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let fixture = try await CrashFixture.start(scenario, prefix: "effects", rotation: .everyMessage)

            // Act
            let run = try await fixture.effectsRounds(1_000, choosing: .seeded, seed: 0xC10)

            // Assert
            #expect(run.diedAtEvery(CrashFixture.effectsPoints), "crashes per point: \(run.crashes)")
            #expect(run.outcome.missing.isEmpty)
            #expect(run.outcome.duplicatePlacements.isEmpty)
            #expect(run.outcome.presentations.allSatisfy { $0 == 1 }, "adds per placed event: \(run.outcome.presentations), crashes per point: \(run.crashes)")
            #expect(run.peerDecryptedEachOnce)
            #expect(run.outcome.openShares.isEmpty)
            #expect(run.outcome.liveSends.isEmpty)
        }
    }
}
