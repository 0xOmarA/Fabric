import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// DC 16's eviction through the job the runtime registers: whole pages older than the newest kept events leave the
/// main sequence, a gap with the boundary token takes their place, and nothing derived from them stays behind.
@Suite(.scratchDirectory)
struct EvictionTests {
    /// 5,600 messages in sync batches of 100 (each batch's oldest event carries its `prev_batch` as page boundary),
    /// a reaction among the oldest, the account read to the newest; the store far over a 1-byte budget. The run keeps
    /// exactly the newest 5,000 events, the oldest item becomes a gap of cause `eviction` whose backward token is the
    /// boundary token of the first kept event (the 601st, whose batch `prev_batch` is `h-p6`), and the evicted events
    /// leave with their rows, search documents, relation rows and page boundaries.
    @Test func evictionKeepsTheNewest5000AndLeavesAGapWithTheBoundaryToken() async throws {
        // Arrange
        let store = try await CompactionStore.make()
        let room = try RoomId("!history:example.org")
        try await store.join(room)
        var events = (0..<5_600).map { TestEvent.message("$h\($0)", body: "h word\($0)", at: 1_700_000_100_000 + Int64($0)) }
        events[10] = TestEvent.reaction("$h10", to: "$h5", at: 1_700_000_100_010)
        try await store.syncBatches(events, prefix: "h", in: room)
        try await store.read(upTo: try EventId("$h5599"), in: room)
        try await store.endGapWork()
        let searchBefore = try await store.count(.searchRows)
        let relationsBefore = try await store.count(.relations)
        let eventsBefore = try await store.count(.events)

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy()))
        let main = try await store.main(of: room)
        let gap = try await store.gap(try #require(main.first?.gap))

        // Assert
        #expect(main.filter { $0.kind == 1 }.count == 5_000)
        #expect(main.first?.kind == 2)
        #expect(main.dropFirst().first?.event == "$h600")
        #expect(main.last?.event == "$h5599")
        #expect(gap?.backward == "h-p6")
        #expect(gap?.cause == GapCause.eviction.rawValue)
        #expect(relationsBefore == 1)
        #expect(try await store.count(.relations) == 0)
        #expect(searchBefore - (try await store.count(.searchRows)) == 599)
        #expect(try await store.count(.boundaries) == 50)
        #expect(eventsBefore - (try await store.count(.events)) == 600)
        await store.release()
    }
}
