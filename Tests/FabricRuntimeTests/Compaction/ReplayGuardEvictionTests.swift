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
    /// An encrypted room, whose sync pages hold 5 events, receives 15 Megolm messages of one session, all decrypted
    /// (15 index uses); eviction keeps the newest 3 (whole pages: 5 stay). Then 15 more messages of the same session
    /// arrive and are decrypted, and a run the commit period starts again keeps the newest 3 (5 stay): the first run
    /// ended over the one-byte budget, and 15 events do not grow the store by the 5% that would start one by size.
    /// After each round the replay guard holds exactly one row per retained decrypted event, not one per event ever
    /// received (30), every evicted event's decrypted payload is gone, and the session stays (EI never deletes inbound
    /// sessions), so a later page can decrypt the evicted events again.
    @Test func replayGuardResidueStaysBoundedUnderEviction() async throws {
        // Arrange
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(5))
        let room = try RoomId("!secret:example.org")
        try await store.join(room)
        let initial = try Megolm.newOutbound()
        var session = initial
        let first = try await store.encryptedHistory(15, prefix: "e", in: room, session: &session, deliverFrom: initial)
        try await store.read(upTo: first[14], in: room)
        try await store.endGapWork()
        let usesAfterFirstDecryption = try await store.count(.indexUses)

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 3)))
        let usesAfterFirstEviction = try await store.count(.indexUses)
        let decryptedAfterFirstEviction = try await store.count(.decrypted)
        let second = try await store.encryptedHistory(15, prefix: "f", in: room, session: &session, deliverFrom: nil)
        try await store.read(upTo: second[14], in: room)
        try await store.endGapWork()
        let usesAfterSecondDecryption = try await store.count(.indexUses)
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 3, periodCommits: 1)))
        let retained = try await store.main(of: room).filter { $0.kind == 1 }.count

        // Assert
        #expect(usesAfterFirstDecryption == 15)
        #expect(usesAfterFirstEviction == 5)
        #expect(decryptedAfterFirstEviction == 5)
        #expect(usesAfterSecondDecryption == 20)
        #expect(retained == 5)
        #expect(try await store.count(.indexUses) == Int64(retained))
        #expect(try await store.count(.decrypted) == Int64(retained))
        #expect(try await store.count(.inboundSessions) == 1)
        await store.release()
    }
}
