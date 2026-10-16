import FabricTestScratchTesting
import Testing

/// Kills at every named crash point of the sync and crypto pipelines across `FabricHost` processes (backbone 2.2, 2.4,
/// 11; EI 1.2 E2, 1.16; C10, C18, C25): BB-A4's system variant and C10, two rounds at every point. A round starts two
/// hosts, so the 1,200- and 1,000-round soaks of the same rounds are `CrashAtomicityLongTests` (CR-W10-8).
@Suite(.serialized, .scratchDirectory)
struct CrashAtomicitySystemTests {
    /// The rounds at each BB-A4 point: two, so every point is reached once more after a death at it.
    static let syncBatchRoundsPerPoint = 2

    /// BB-A4 (system variant): two rounds at each of `sync.afterParse`, `e2ee.afterToDevice(k)`, `sync.afterSegment(k)`,
    /// `sync.afterStatePart(k)`, `sync.beforeCommit` and `sync.afterCommitBeforePublish` (`CrashFixture.syncBatchRounds`:
    /// with no host running, nio changes the topic and sends three messages in new Megolm sessions, a state-part round
    /// also joins a room whose state the proxy inflates past one part; an app host armed at the point dies there and the
    /// next applies the batch again). Every point killed a host; every message decrypts and is placed exactly once and
    /// is presented exactly once, no message alerting twice (PN 1.8.3); every joined state-part room holds its join's
    /// timeline and every member of its state parts, the account joined; a host killed before its batch's final unit
    /// left the stored position at the batch's `since` (CR-W10-11). A stored position ahead of its effects would lose
    /// messages and room units, and one behind them would place them twice.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(30)))
    func syncBatchIsAtomicAtEveryCrashPoint() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let fixture = try await CrashFixture.start(scenario, prefix: "atomic", rotation: .roomDefault)

            // Act
            let run = try await fixture.syncBatchRounds(perPoint: Self.syncBatchRoundsPerPoint)

            // Assert
            #expect(run.diedAtEvery(CrashFixture.syncBatchPoints), "crashes per point: \(run.crashes)")
            #expect(run.outcome.missing.isEmpty)
            #expect(run.outcome.duplicatePlacements.isEmpty)
            #expect(run.outcome.presentations.allSatisfy { $0 == 1 }, "adds per placed event: \(run.outcome.presentations), crashes per point: \(run.crashes)")
            #expect(run.outcome.alertCounts.allSatisfy { $0 <= 1 })
            #expect(run.inflatedRooms.count == CrashFixture.inflatedRoomCount(perPoint: Self.syncBatchRoundsPerPoint), "inflated rooms: \(run.inflatedRooms.count)")
            #expect(run.inflatedRooms.allSatisfy { $0.isComplete }, "inflated rooms: \(run.inflatedRooms)")
            #expect(run.positionsAtDeath.allSatisfy { $0.isKept }, "positions at death: \(run.positionsAtDeath)")
        }
    }

    /// C10: two rounds at each of `e2ee.afterToDevice(0)`, `e2ee.afterOlmSuccessorBeforeCommit`,
    /// `e2ee.afterShareCommitBeforePut`, `e2ee.afterToDevicePutBeforeRecord`, `e2ee.afterKeyBatchGenerated`,
    /// `e2ee.afterKeyUploadPutBeforeRecord`, `send.afterFreezeBeforePut` and `send.afterPutBeforeRecord`, in turn
    /// (`CrashFixture.effectsRounds`: nio sends a seeded random batch, the account writes a message in a second room where
    /// each of its messages starts a new Megolm session shared with nio over Olm (in nio's room it would read nio's
    /// messages and withdraw their notifications), a key-upload round first drains its one-time keys; an app host armed at the point dies there and the next completes the round). Every point killed a host;
    /// every nio message is decrypted and placed once and presented once (position equals applied effects), nio decrypts
    /// each of the account's messages exactly once (Olm and Megolm agree with nio, nothing went out without its keys),
    /// the server holds one event of the account per message (a resend under a new transaction ID reaches nio only as an
    /// undecryptable replay, CR-W10-11), no key share is left owing its to-device request and no send intent is left
    /// live.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(30)))
    func cryptoEffectsAndPositionAtomicAtEveryKillPoint() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let fixture = try await CrashFixture.start(scenario, prefix: "effects", rotation: .everyMessage)

            // Act
            let run = try await fixture.effectsRounds(2 * CrashFixture.effectsPoints.count, choosing: .cycling, seed: 0xC10)

            // Assert
            #expect(run.diedAtEvery(CrashFixture.effectsPoints), "crashes per point: \(run.crashes)")
            #expect(run.outcome.missing.isEmpty)
            #expect(run.outcome.duplicatePlacements.isEmpty)
            #expect(run.outcome.presentations.allSatisfy { $0 == 1 }, "adds per placed event: \(run.outcome.presentations), crashes per point: \(run.crashes)")
            #expect(run.peerDecryptedEachOnce)
            #expect(run.serverHoldsOneEventPerMessage, "account events at the server: \(run.accountEventsAtServer.count), messages written: \(run.written.count)")
            #expect(run.outcome.openShares.isEmpty)
            #expect(run.outcome.liveSends.isEmpty)
        }
    }
}
