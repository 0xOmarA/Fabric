import FabricCore
import FabricNotify
import FabricProtocol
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

    /// PN 1.7.3: room A (300 messages, horizon at its first) is evicted down to its newest 50; its horizon moves to the
    /// first kept event in the evicting transaction, and a page that brings the evicted range back places every event
    /// below it, so none can become a notification candidate again; the page records its `end` as a boundary. Room B
    /// has a gap whose notification gap fill is open, with 100 messages after it: the range beside that gap is never
    /// evicted, and the gap keeps its token and its work.
    @Test func evictionMovesTheNotifyHorizonAndNeverCrossesOpenGapWork() async throws {
        // Arrange
        let store = try await CompactionStore.make()
        let roomA = try RoomId("!a:example.org")
        let roomB = try RoomId("!b:example.org")
        try await store.join(roomA)
        try await store.join(roomB)
        let historyA = try await store.history(300, prefix: "a", in: roomA)
        try await store.history(100, prefix: "b", in: roomB)
        let laterB = (100..<300).map { TestEvent.message("$b\($0)", body: "b word\($0)", at: 1_700_000_200_000 + Int64($0)) }
        try await store.syncBatches(laterB, prefix: "b2", in: roomB, firstLimited: .limited)
        try await store.read(upTo: historyA[299], in: roomA)
        try await store.read(upTo: try EventId("$b299"), in: roomB)
        try await store.endGapWork()
        try await store.setHorizon(of: roomA, at: historyA[0])
        let itemsB = try await store.main(of: roomB)
        let gapB = try #require(itemsB.dropFirst().first { $0.gap != nil }?.gap)
        try await store.openGapWork(on: gapB, in: roomB)
        let mainBBefore = try await store.main(of: roomB)
        let boundariesBefore = try await store.count(.boundaries)

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 50)))
        let mainA = try await store.main(of: roomA)
        let horizon = try #require(try await store.horizon(of: roomA))
        let evictionGap = try #require(mainA.first?.gap)
        let returning = (100..<200).reversed().map { TestEvent.message("$a\($0)", body: "a word\($0)", at: 1_700_000_100_000 + Int64($0)) }
        let page = try await store.page(returning, into: GapID(evictionGap), end: "a-p1", in: roomA)
        let mainB = try await store.main(of: roomB)

        // Assert
        let keptFrom = try #require(mainA.first { $0.event == "$a200" }?.key)
        #expect(horizon.key == keptFrom)
        #expect(horizon.cause == HorizonCause.eviction.rawValue)
        #expect(page.placedInMain.count == 100)
        #expect(page.placedInMain.allSatisfy { $0.order.bytes.lexicographicallyPrecedes(horizon.key) })
        #expect(try await store.count(.boundaries) == boundariesBefore - 1)
        #expect(mainB == mainBBefore)
        #expect(try await store.gap(gapB)?.backward == "b2-p0")
        #expect(try await store.count(.gapWork) == 1)
        await store.release()
    }

    /// DC 16 "Interning" (attack R2-PERFORMANCE-07): after its candidates were pruned, 300 messages are evicted down to
    /// the newest 50. The evicted events keep their `event_ref` row only where a kept row names them (Alice's receipt
    /// at `$r5`, a fetch-by-ID record of `$r7`); the rest lose it, the greatest integer is never handed out again, and a
    /// page that brings `$r8` back interns it anew above every integer used before.
    @Test func evictionDeletesOnlyUnreferencedEventRefs() async throws {
        // Arrange
        let store = try await CompactionStore.make()
        let room = try RoomId("!refs:example.org")
        try await store.join(room)
        let history = try await store.history(300, prefix: "r", in: room)
        try await store.read(upTo: history[299], in: room)
        try await store.receipt(of: CompactionStore.alice, at: history[5], in: room)
        try await store.recordFetch(of: history[7], in: room, outcome: .stored, atCommit: 1)
        try await store.endGapWork()
        try await store.pruneCandidates()
        let referencesBefore = try await store.count(.eventReferences)
        let greatest = try await store.count(.maxEventNid)
        let oldNid = try #require(try await store.nid(of: history[8]))

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 50)))
        let referencesAfter = try await store.count(.eventReferences)
        let kept = [try await store.isInterned(history[5]), try await store.isInterned(history[7]), try await store.isInterned(history[8])]
        let gap = try #require(try await store.main(of: room).first?.gap)
        _ = try await store.page([TestEvent.message("$r8", body: "r word8", at: 1_700_000_100_008)], into: GapID(gap), end: "r-p0", in: room)
        let newNid = try #require(try await store.nid(of: history[8]))

        // Assert
        #expect(kept == [true, true, false])
        #expect(referencesBefore - referencesAfter == 198)
        #expect(try await store.count(.maxEventNid) >= greatest)
        #expect(newNid.value > greatest)
        #expect(newNid != oldNid)
        await store.release()
    }

    /// DC 16 "Deleted rows": after its candidates were pruned, 300 messages are evicted down to the newest 50 (the
    /// newest page of 100 stays) while one kept row of one table names `$n5` and nothing else does: a receipt, a
    /// threaded receipt's root, a desired own marker or its thread root, a thread unread scope's root or the fully-read
    /// marker (a second event the row names is the newest, which stays; a thread's latest reply is never evicted, the
    /// thread holds it in place). `$n5` keeps its `event_ref` row, so the row's integer still resolves to its event ID,
    /// while `$n6`, which nothing names and which does not hold the greatest integer, loses its own.
    @Test(arguments: KeptNamingRow.outsideThreads)
    func evictionKeepsTheEventReferenceThatOneKeptRowNames(_ row: KeptNamingRow) async throws {
        // Arrange
        let store = try await CompactionStore.make()
        let room = try RoomId("!names:example.org")
        try await store.join(room)
        let history = try await store.history(300, prefix: "n", in: room)
        try await store.read(upTo: history[299], in: room)
        try await store.name(history[5], by: row, alongside: history[299], in: room)
        try await store.endGapWork()
        try await store.pruneCandidates()

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 50)))
        let interned = [try await store.isInterned(history[5]), try await store.isInterned(history[6])]

        // Assert
        #expect(try await store.count(.messages, in: room) == 100)
        #expect(interned == [true, false], "\(row)")
        await store.release()
    }

    /// Law 11, DC 17 "Job chunk transaction": two rooms of 1,200 read messages evicted down to their newest 200, each in a
    /// store of its own; in the small one Alice and one more member hold a receipt at the 101st message, in the large
    /// one Alice and 6,000 more members. Whether a kept receipt names an evicted event is a seek of that event, never a read
    /// of every receipt of the room, so the costliest eviction chunk of the large room runs no more virtual-machine
    /// steps than the costliest of the small one (counted, not timed), and in both the receipt keeps the named event's
    /// `event_ref` row.
    @Test func evictionChunkCostDoesNotGrowWithTheReceiptsOfTheRoomsMembers() async throws {
        // Arrange
        let small = try await CompactionStore.make(named: "small")
        let large = try await CompactionStore.make(named: "large")
        let room = try RoomId("!crowd:example.org")
        try await small.join(room)
        try await large.join(room)
        let smallHistory = try await small.history(1_200, prefix: "c", in: room)
        let largeHistory = try await large.history(1_200, prefix: "c", in: room)
        try await small.read(upTo: smallHistory[1_199], in: room)
        try await large.read(upTo: largeHistory[1_199], in: room)
        try await small.receipt(of: CompactionStore.alice, at: smallHistory[100], in: room)
        try await large.receipt(of: CompactionStore.alice, at: largeHistory[100], in: room)
        try await small.receipts(ofMembers: 1, at: smallHistory[100], in: room)
        try await large.receipts(ofMembers: 6_000, at: largeHistory[100], in: room)
        try await small.endGapWork()
        try await large.endGapWork()
        try await small.pruneCandidates()
        try await large.pruneCandidates()

        // Act
        let smallChunks = try await small.drainMeasuring(small.job(policy: CompactionStore.policy(kept: 200))).filter { $0.processedRows > 0 }
        let largeChunks = try await large.drainMeasuring(large.job(policy: CompactionStore.policy(kept: 200))).filter { $0.processedRows > 0 }
        let smallCostliest = try #require(smallChunks.map(\.steps).max())
        let largeCostliest = try #require(largeChunks.map(\.steps).max())

        // Assert
        #expect(largeCostliest <= smallCostliest, "large \(largeCostliest) steps, small \(smallCostliest) steps")
        #expect(try await small.count(.messages, in: room) == 200)
        #expect(try await large.count(.messages, in: room) == 200)
        #expect(try await small.isInterned(smallHistory[100]))
        #expect(try await large.isInterned(largeHistory[100]))
        #expect(!(try await large.isInterned(largeHistory[99])))
        await small.release()
        await large.release()
    }
}
