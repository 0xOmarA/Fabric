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
    /// The newest-kept rule at a policy's own count (production's 5,000 is pinned by `CompactionConstantsTests`, so
    /// the rule runs here at 25 over pages of 5): 40 messages in sync batches of 5 (each batch's oldest event carries
    /// its `prev_batch` as page boundary), a reaction among the oldest, the account read to the newest; the store far
    /// over a 1-byte budget. The run keeps exactly the newest 25 events, the oldest item becomes a gap of cause
    /// `eviction` whose backward token is the boundary token of the first kept event (the 16th, whose batch
    /// `prev_batch` is `h-p3`), and the evicted events leave with their rows, search documents, relation rows and page
    /// boundaries.
    @Test func evictionKeepsTheNewest5000AndLeavesAGapWithTheBoundaryToken() async throws {
        // Arrange
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(5))
        let room = try RoomId("!history:example.org")
        try await store.join(room)
        var events = (0..<40).map { TestEvent.message("$h\($0)", body: "h word\($0)", at: 1_700_000_100_000 + Int64($0)) }
        events[10] = TestEvent.reaction("$h10", to: "$h5", at: 1_700_000_100_010)
        try await store.syncBatches(events, prefix: "h", in: room)
        try await store.read(upTo: try EventId("$h39"), in: room)
        try await store.endGapWork()
        let searchBefore = try await store.count(.searchRows)
        let relationsBefore = try await store.count(.relations)
        let eventsBefore = try await store.count(.events)

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 25)))
        let main = try await store.main(of: room)
        let gap = try await store.gap(try #require(main.first?.gap))

        // Assert
        #expect(main.filter { $0.kind == 1 }.count == 25)
        #expect(main.first?.kind == 2)
        #expect(main.dropFirst().first?.event == "$h15")
        #expect(main.last?.event == "$h39")
        #expect(gap?.backward == "h-p3")
        #expect(gap?.cause == GapCause.eviction.rawValue)
        #expect(relationsBefore == 1)
        #expect(try await store.count(.relations) == 0)
        #expect(searchBefore - (try await store.count(.searchRows)) == 14)
        #expect(try await store.count(.boundaries) == 5)
        #expect(eventsBefore - (try await store.count(.events)) == 15)
        await store.release()
    }

    /// PN 1.7.3, over pages of 10: room A (30 messages, horizon at its first) is evicted down to its newest 5; its
    /// horizon moves to the first kept event in the evicting transaction, and a page that brings the evicted range back
    /// places every event below it, so none can become a notification candidate again; the page records its `end` as a
    /// boundary. Room B has a gap whose notification gap fill is open, with 20 messages after it: the range beside that
    /// gap is never evicted, and the gap keeps its token and its work.
    @Test func evictionMovesTheNotifyHorizonAndNeverCrossesOpenGapWork() async throws {
        // Arrange
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(10))
        let roomA = try RoomId("!a:example.org")
        let roomB = try RoomId("!b:example.org")
        try await store.join(roomA)
        try await store.join(roomB)
        let historyA = try await store.history(30, prefix: "a", in: roomA)
        try await store.history(10, prefix: "b", in: roomB)
        let laterB = (10..<30).map { TestEvent.message("$b\($0)", body: "b word\($0)", at: 1_700_000_200_000 + Int64($0)) }
        try await store.syncBatches(laterB, prefix: "b2", in: roomB, firstLimited: .limited)
        try await store.read(upTo: historyA[29], in: roomA)
        try await store.read(upTo: try EventId("$b29"), in: roomB)
        try await store.endGapWork()
        try await store.setHorizon(of: roomA, at: historyA[0])
        let itemsB = try await store.main(of: roomB)
        let gapB = try #require(itemsB.dropFirst().first { $0.gap != nil }?.gap)
        try await store.openGapWork(on: gapB, in: roomB)
        let mainBBefore = try await store.main(of: roomB)
        let boundariesBefore = try await store.count(.boundaries)

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 5)))
        let mainA = try await store.main(of: roomA)
        let horizon = try #require(try await store.horizon(of: roomA))
        let evictionGap = try #require(mainA.first?.gap)
        let returning = (10..<20).reversed().map { TestEvent.message("$a\($0)", body: "a word\($0)", at: 1_700_000_100_000 + Int64($0)) }
        let page = try await store.page(returning, into: GapID(evictionGap), end: "a-p1", in: roomA)
        let mainB = try await store.main(of: roomB)

        // Assert
        let keptFrom = try #require(mainA.first { $0.event == "$a20" }?.key)
        #expect(horizon.key == keptFrom)
        #expect(horizon.cause == HorizonCause.eviction.rawValue)
        #expect(page.placedInMain.count == 10)
        #expect(page.placedInMain.allSatisfy { $0.order.bytes.lexicographicallyPrecedes(horizon.key) })
        #expect(try await store.count(.boundaries) == boundariesBefore - 1)
        #expect(mainB == mainBBefore)
        #expect(try await store.gap(gapB)?.backward == "b2-p0")
        #expect(try await store.count(.gapWork) == 1)
        await store.release()
    }

    /// DC 16 "Interning" (attack R2-PERFORMANCE-07), over pages of 10: after its candidates were pruned, 30 messages
    /// are evicted down to the newest 5 (the 20 of the two older pages leave). The evicted events keep their `event_ref`
    /// row only where a kept row names them (Alice's receipt at `$r5`, a fetch-by-ID record of `$r7`); the other 18 lose
    /// it, the greatest integer is never handed out again, and a page that brings `$r8` back interns it anew above every
    /// integer used before.
    @Test func evictionDeletesOnlyUnreferencedEventRefs() async throws {
        // Arrange
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(10))
        let room = try RoomId("!refs:example.org")
        try await store.join(room)
        let history = try await store.history(30, prefix: "r", in: room)
        try await store.read(upTo: history[29], in: room)
        try await store.receipt(of: CompactionStore.alice, at: history[5], in: room)
        try await store.recordFetch(of: history[7], in: room, outcome: .stored, atCommit: 1)
        try await store.endGapWork()
        try await store.pruneCandidates()
        let referencesBefore = try await store.count(.eventReferences)
        let greatest = try await store.count(.maxEventNid)
        let oldNid = try #require(try await store.nid(of: history[8]))

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 5)))
        let referencesAfter = try await store.count(.eventReferences)
        let kept = [try await store.isInterned(history[5]), try await store.isInterned(history[7]), try await store.isInterned(history[8])]
        let gap = try #require(try await store.main(of: room).first?.gap)
        _ = try await store.page([TestEvent.message("$r8", body: "r word8", at: 1_700_000_100_008)], into: GapID(gap), end: "r-p0", in: room)
        let newNid = try #require(try await store.nid(of: history[8]))

        // Assert
        #expect(kept == [true, true, false])
        #expect(referencesBefore - referencesAfter == 18)
        #expect(try await store.count(.maxEventNid) >= greatest)
        #expect(newNid.value > greatest)
        #expect(newNid != oldNid)
        await store.release()
    }

    /// DC 16 "Interning", over pages of 10: 30 messages whose notification candidates are not pruned yet, Alice's receipt
    /// at `$r5`; eviction keeps the newest 5, so the 20 events of the two older pages leave while a candidate (and for
    /// `$r5` the receipt too) still names each: all 20 keep their `event_ref` row and are recorded as interning residue.
    /// Once the candidates are pruned and Alice's receipt moves on to the newest message, the next run releases all 20
    /// rows and their records, so the residue follows the rows that name it rather than every event ever evicted.
    @Test func evictedEventsReleaseTheirIntegersOnceNoKeptRowNamesThem() async throws {
        // Arrange
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(10))
        let room = try RoomId("!residue:example.org")
        try await store.join(room)
        let history = try await store.history(30, prefix: "r", in: room)
        try await store.read(upTo: history[29], in: room)
        try await store.receipt(of: CompactionStore.alice, at: history[5], in: room)
        try await store.endGapWork()
        let job = store.job(policy: CompactionStore.policy(kept: 5, periodCommits: 1))
        let referencesBefore = try await store.count(.eventReferences)
        try await store.drain(job)
        let referencesAfterEviction = try await store.count(.eventReferences)
        let marksAfterEviction = try await store.count(.residueMarks)
        let greatest = try await store.count(.maxEventNid)

        // Act
        try await store.pruneCandidates()
        try await store.receipt(of: CompactionStore.alice, at: history[29], in: room)
        try await store.drain(job)

        // Assert
        #expect(try await store.count(.messages, in: room) == 10)
        #expect(referencesAfterEviction == referencesBefore)
        #expect(marksAfterEviction == 20)
        #expect(referencesBefore - (try await store.count(.eventReferences)) == 20)
        #expect(try await store.count(.residueMarks) == 0)
        #expect(!(try await store.isInterned(history[5])))
        #expect(try await store.count(.maxEventNid) == greatest)
        await store.release()
    }

    /// DC 16 "Deleted rows", over pages of 10: after its candidates were pruned, 30 messages are evicted down to the
    /// newest 5 (the newest page of 10 stays) while one kept row of one table names `$n5` and nothing else does: a receipt, a
    /// threaded receipt's root, a desired own marker or its thread root, or the fully-read marker (a second event the
    /// row names is the newest, which stays; a thread's latest reply is never evicted, the thread holds it in place; a
    /// thread unread scope is dropped by the eviction's recount, see the next test). `$n5` keeps its `event_ref` row, so
    /// the row's integer still resolves to its event ID, while `$n6`, which nothing names and which does not hold the
    /// greatest integer, loses its own.
    @Test(arguments: KeptNamingRow.keptThroughAnEviction)
    func evictionKeepsTheEventReferenceThatOneKeptRowNames(_ row: KeptNamingRow) async throws {
        // Arrange
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(10))
        let room = try RoomId("!names:example.org")
        try await store.join(room)
        let history = try await store.history(30, prefix: "n", in: room)
        try await store.read(upTo: history[29], in: room)
        try await store.name(history[5], by: row, alongside: history[29], in: room)
        try await store.endGapWork()
        try await store.pruneCandidates()

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 5)))
        let interned = [try await store.isInterned(history[5]), try await store.isInterned(history[6])]

        // Assert
        #expect(try await store.count(.messages, in: room) == 10)
        #expect(interned == [true, false], "\(row)")
        await store.release()
    }

    /// DC 16 "Interning" and DC 11.4: a thread unread scope rooted at `$n5`, which no thread has, is the only row naming
    /// it when its page is evicted (its candidates were pruned). The eviction places no event, so the unread recount of
    /// its transaction drops the scope, and the integer the purge kept for it is interning residue that nothing names any
    /// more: the same run releases it, as it releases `$n6`, which nothing named at all.
    @Test func evictionReleasesTheIntegerOfAThreadUnreadScopeTheRecountDropped() async throws {
        // Arrange
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(10))
        let room = try RoomId("!names:example.org")
        try await store.join(room)
        let history = try await store.history(30, prefix: "n", in: room)
        try await store.read(upTo: history[29], in: room)
        try await store.name(history[5], by: .unreadRoot, alongside: history[29], in: room)
        try await store.endGapWork()
        try await store.pruneCandidates()
        let scopesBefore = try await store.unread(of: room).filter { $0.scope == 3 }.count

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 5)))
        let interned = [try await store.isInterned(history[5]), try await store.isInterned(history[6])]
        let scopesAfter = try await store.unread(of: room).filter { $0.scope == 3 }.count

        // Assert
        #expect(scopesBefore == 1)
        #expect(scopesAfter == 0)
        #expect(try await store.count(.messages, in: room) == 10)
        #expect(interned == [false, false])
        #expect(try await store.count(.residueMarks) == 0)
        await store.release()
    }

    /// DC 16 and DC 17 "Job chunk transaction": eviction works in chunks of the policy's events, so no chunk holds the
    /// writer for a room's whole evictable history. Over pages of 2 with chunks of at most 4 events and 8 rows
    /// (production's 200 and 500 are pinned by `CompactionConstantsTests`), a room of 16 read messages is evicted down
    /// to its newest 4 with a 1-byte budget, its notification candidates pruned beforehand. The run's first chunks are
    /// exactly the ledger's budget trim of the messages' 16 history records in chunks of 8 rows (8, 8) and then the
    /// 12 evicted messages in three chunks of two whole pages (4, 4, 4), never one chunk of 12.
    @Test func evictionLargerThanAChunkRunsInChunksOfThePolicysEvents() async throws {
        // Arrange
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(2))
        let room = try RoomId("!chunked:example.org")
        try await store.join(room)
        let events = try await store.history(16, prefix: "e", in: room)
        try await store.read(upTo: events[15], in: room)
        try await store.endGapWork()
        try await store.pruneCandidates()

        // Act
        let outcomes = try await store.drain(store.job(policy: CompactionStore.policy(kept: 4, eventsPerChunk: 4, rowsPerChunk: 8)))

        // Assert
        let chunks = [8, 8, 4, 4, 4].map { JobOutcome.progressed(processed: $0) }
        #expect(Array(outcomes.prefix(5)) == chunks, "\(outcomes)")
        #expect(try await store.count(.messages, in: room) == 4)
        await store.release()
    }

    /// Law 11, DC 17 "Job chunk transaction", over pages of 10 and chunks of at most 10 events: two rooms of 30 read
    /// messages evicted down to their newest 10 in two chunks, each in a store of its own; in the small one Alice and one
    /// more member hold a receipt at the 11th message, in the large one Alice and 300 more members, 30 times a chunk's
    /// events.
    /// Whether a kept receipt names an evicted event is a seek of that event, never a read of every receipt of the room,
    /// so the costliest eviction chunk of the large room runs no more virtual-machine steps than the costliest of the
    /// small one (counted, not timed; a read of the receipts would add hundreds), and in both the receipt keeps the
    /// named event's `event_ref` row.
    @Test func evictionChunkCostDoesNotGrowWithTheReceiptsOfTheRoomsMembers() async throws {
        // Arrange
        let small = try await CompactionStore.make(named: "small", spacing: CompactionStore.spacing(10))
        let large = try await CompactionStore.make(named: "large", spacing: CompactionStore.spacing(10))
        let room = try RoomId("!crowd:example.org")
        try await small.join(room)
        try await large.join(room)
        let smallHistory = try await small.history(30, prefix: "c", in: room)
        let largeHistory = try await large.history(30, prefix: "c", in: room)
        try await small.read(upTo: smallHistory[29], in: room)
        try await large.read(upTo: largeHistory[29], in: room)
        try await small.receipt(of: CompactionStore.alice, at: smallHistory[10], in: room)
        try await large.receipt(of: CompactionStore.alice, at: largeHistory[10], in: room)
        try await small.receipts(ofMembers: 1, at: smallHistory[10], in: room)
        try await large.receipts(ofMembers: 300, at: largeHistory[10], in: room)
        try await small.endGapWork()
        try await large.endGapWork()
        try await small.pruneCandidates()
        try await large.pruneCandidates()

        // Act
        let smallChunks = try await small.drainMeasuring(small.job(policy: CompactionStore.policy(kept: 10, eventsPerChunk: 10))).filter { $0.processedRows > 0 }
        let largeChunks = try await large.drainMeasuring(large.job(policy: CompactionStore.policy(kept: 10, eventsPerChunk: 10))).filter { $0.processedRows > 0 }
        let smallCostliest = try #require(smallChunks.map(\.steps).max())
        let largeCostliest = try #require(largeChunks.map(\.steps).max())

        // Assert
        #expect(largeCostliest <= smallCostliest, "large \(largeCostliest) steps, small \(smallCostliest) steps")
        #expect(smallChunks.count == largeChunks.count)
        #expect(try await small.count(.messages, in: room) == 10)
        #expect(try await large.count(.messages, in: room) == 10)
        #expect(try await small.isInterned(smallHistory[10]))
        #expect(try await large.isInterned(largeHistory[10]))
        #expect(!(try await large.isInterned(largeHistory[9])))
        await small.release()
        await large.release()
    }
}
