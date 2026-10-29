import FabricCore
import FabricCrypto
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// EI 1.5 under DC 16's eviction (attack R2-PERFORMANCE-07): the replay guard holds no event integer and its residue
/// follows the retained events, however many events the store has ever received.
@Suite(.scratchDirectory)
struct ReplayGuardEvictionTests {
    /// An encrypted room, whose sync pages hold 10 events, receives 30 Megolm messages of one session, all decrypted
    /// (30 index uses); eviction keeps the newest 5 (whole pages: 10 stay). Then 30 more messages of the same session
    /// arrive and are decrypted, and a run the commit period starts again keeps the newest 5 (10 stay): the first run
    /// ended over the one-byte budget, and 30 events do not grow the store by the 5% that would start one by size. After each round the replay guard
    /// holds exactly one row per retained decrypted event, not one per event ever received (60), every evicted event's
    /// decrypted payload is gone, and the session stays (EI never deletes inbound sessions), so a later page can decrypt
    /// the evicted events again.
    @Test func replayGuardResidueStaysBoundedUnderEviction() async throws {
        // Arrange
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(10))
        let room = try RoomId("!secret:example.org")
        try await store.join(room)
        let initial = try Megolm.newOutbound()
        var session = initial
        let first = try await store.encryptedHistory(30, prefix: "e", in: room, session: &session, deliverFrom: initial)
        try await store.read(upTo: first[29], in: room)
        try await store.endGapWork()
        let usesAfterFirstDecryption = try await store.count(.indexUses)

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 5)))
        let usesAfterFirstEviction = try await store.count(.indexUses)
        let decryptedAfterFirstEviction = try await store.count(.decrypted)
        let second = try await store.encryptedHistory(30, prefix: "f", in: room, session: &session, deliverFrom: nil)
        try await store.read(upTo: second[29], in: room)
        try await store.endGapWork()
        let usesAfterSecondDecryption = try await store.count(.indexUses)
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 5, periodCommits: 1)))
        let retained = try await store.main(of: room).filter { $0.kind == 1 }.count

        // Assert
        #expect(usesAfterFirstDecryption == 30)
        #expect(usesAfterFirstEviction == 10)
        #expect(decryptedAfterFirstEviction == 10)
        #expect(usesAfterSecondDecryption == 40)
        #expect(retained == 10)
        #expect(try await store.count(.indexUses) == Int64(retained))
        #expect(try await store.count(.decrypted) == Int64(retained))
        #expect(try await store.count(.inboundSessions) == 1)
        await store.release()
    }
}
