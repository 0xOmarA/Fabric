import FabricCore
import FabricCrypto
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// DC 16's eviction rules one by one, through the job the runtime registers (`AccountCompaction`) over the real
/// participants: what a range may never hold or reach, which rooms the job may touch, what a purge keeps, and the
/// integer it never hands out twice. Each test sets up a store where breaking its one rule changes what is evicted. The
/// stores record a sync page boundary every 10 items, so a few pages take a few dozen events.
@Suite(.scratchDirectory)
struct EvictionRuleTests {
    /// DC 16 "Undecryptable events (no session held) are never evicted": an encrypted room holds 10 messages of a
    /// session the account never received, then 20 of one it holds, read to the newest; eviction keeps the newest 5.
    /// The decryptable range behind the undecryptable messages leaves (its oldest page), while every undecryptable
    /// message stays placed with its row and its undecryptable record, although it is older.
    @Test func undecryptableEventsAreNeverEvicted() async throws {
        // Arrange
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(10))
        let room = try RoomId("!held:example.org")
        try await store.join(room)
        try await store.markEncrypted(room)
        var missing = try Megolm.newOutbound()
        let undecryptable = try await store.encryptedHistory(10, prefix: "u", in: room, session: &missing, deliverFrom: nil)
        let initial = try Megolm.newOutbound()
        var held = initial
        let readable = try await store.encryptedHistory(20, prefix: "d", in: room, session: &held, deliverFrom: initial)
        try await store.read(upTo: readable[19], in: room)
        try await store.endGapWork()
        let undecryptableBefore = try await store.undecryptable(in: room)

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 5)))
        let placed = Set(try await store.main(of: room).compactMap(\.event))

        // Assert
        #expect(undecryptableBefore == 10)
        #expect(undecryptable.filter { !placed.contains($0.rawValue) }.isEmpty)
        #expect(try await store.undecryptable(in: room) == 10)
        #expect(try await store.isStored(undecryptable[0]))
        #expect(readable[0..<10].filter { placed.contains($0.rawValue) }.isEmpty)
        #expect(readable[10..<20].filter { !placed.contains($0.rawValue) }.isEmpty)
        await store.release()
    }

    /// DC 16, bounded growth: eviction always makes progress. An encrypted room holds 70 messages of a session the
    /// account never received, a readable page of 5, a thread of a root and 69 replies, then 10 readable messages, in
    /// sync batches of 75 (so the thread's root and the sixth of the newest messages carry page boundaries), read to
    /// the newest; eviction keeps the newest 5 in chunks of one event, whose walk reads 68 items at a time. Each block
    /// of held events is longer than one walk, the undecryptable one held by EI's participant and the thread by the
    /// walk itself, and the readable page ends right before the thread's root: both readable ranges behind the blocks
    /// leave, while every held event stays placed and the newest 5 stay.
    @Test func heldEventsBeyondOneWalkNeverStopTheEvictionOfTheEventsAfterThem() async throws {
        // Arrange
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(5))
        let room = try RoomId("!walk:example.org")
        try await store.join(room)
        try await store.markEncrypted(room)
        var missing = try Megolm.newOutbound()
        let undecryptable = try CompactionStore.encryptedMessages(70, prefix: "u", in: room, session: &missing)
        let between = (0..<5).map { TestEvent.message("$a\($0)", body: "a word\($0)", at: 1_700_000_400_000 + Int64($0)) }
        let thread =
            [TestEvent.message("$t0", body: "t root", at: 1_700_000_500_000)]
            + (1..<70).map { TestEvent.threadReply("$t\($0)", root: "$t0", body: "t word\($0)", at: 1_700_000_500_000 + Int64($0)) }
        let newest = (0..<10).map { TestEvent.message("$d\($0)", body: "d word\($0)", at: 1_700_000_600_000 + Int64($0)) }
        try await store.syncBatches(undecryptable + between + thread + newest, prefix: "w", in: room, batch: 75)
        try await store.decrypt(undecryptable, in: room, deliverFrom: nil)
        try await store.read(upTo: try EventId("$d9"), in: room)
        try await store.endGapWork()

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 5, eventsPerChunk: 1)))
        let placed = Set(try await store.main(of: room).compactMap(\.event))

        // Assert
        #expect((undecryptable + thread).filter { !placed.contains($0.id) }.isEmpty)
        #expect(try await store.undecryptable(in: room) == 70)
        #expect(between.filter { placed.contains($0.id) }.isEmpty)
        #expect(newest[0..<5].filter { placed.contains($0.id) }.isEmpty)
        #expect(newest[5..<10].filter { !placed.contains($0.id) }.isEmpty)
        await store.release()
    }

    /// DC 16, bounded growth: a page longer than one walk still leaves. A room records a sync page boundary every 70
    /// items and holds a page of 70 messages and 10 newer ones, read to the newest; eviction keeps the newest 5 in
    /// chunks of one event, whose walk reads 68 items at a time, so no item of the first window ends the oldest page and
    /// only a wider window finds its end. The oldest page leaves whole, and the 10 newer messages stay.
    @Test func aPageLongerThanOneWalkIsStillEvicted() async throws {
        // Arrange
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(70))
        let room = try RoomId("!long:example.org")
        try await store.join(room)
        let events = try await store.history(80, prefix: "l", in: room)
        try await store.read(upTo: events[79], in: room)
        try await store.endGapWork()

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 5, eventsPerChunk: 1)))
        let placed = Set(try await store.main(of: room).compactMap(\.event))

        // Assert
        #expect(events[0..<70].filter { placed.contains($0.rawValue) }.isEmpty)
        #expect(events[70..<80].filter { !placed.contains($0.rawValue) }.isEmpty)
        await store.release()
    }

    /// DC 16 "Eviction": a room-start or visibility boundary that opened the sequence goes with the range after it,
    /// also when the walk reached that range from a cursor. A limited sync places a page of 70 messages and 10 newer
    /// ones behind a gap, and a back-pagination page without `end` proves the gap empty, so the main sequence opens
    /// with a boundary; eviction keeps the newest 5 in chunks of one event, whose walk reads 68 items at a time. The
    /// first chunk ends its window on the boundary, the next one reads on from there and widens until the oldest page
    /// ends: that page leaves with the boundary, and the sequence then opens with the eviction gap, holds no boundary
    /// and keeps the 10 newer messages.
    @Test func anOpeningBoundaryLeavesWithAPageReachedFromTheWalksCursor() async throws {
        // Arrange
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(70))
        let room = try RoomId("!opening:example.org")
        try await store.join(room)
        let messages = (0..<80).map { TestEvent.message("$o\($0)", body: "o word\($0)", at: 1_700_000_100_000 + Int64($0)) }
        try await store.syncBatches(messages, prefix: "o", in: room, firstLimited: .limited)
        let gap = try #require(try await store.main(of: room).first?.gap)
        _ = try await store.page([], into: GapID(gap), end: nil, in: room)
        try await store.read(upTo: try EventId("$o79"), in: room)
        try await store.endGapWork()
        let openedBy = try await store.main(of: room).first?.kind

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 5, eventsPerChunk: 1)))
        let main = try await store.main(of: room)
        let evictionGap = try await store.gap(try #require(main.compactMap(\.gap).first))

        // Assert
        #expect(openedBy == ItemKind.boundary.rawValue)
        #expect(main.first?.kind == ItemKind.gap.rawValue)
        #expect(evictionGap?.cause == GapCause.eviction.rawValue)
        #expect(!main.contains { $0.kind == ItemKind.boundary.rawValue })
        #expect(main.count == 11)
        #expect(main.compactMap(\.event) == (70..<80).map { "$o\($0)" })
        await store.release()
    }

    /// DC 16 "Keep all encrypted history on this Mac": an encrypted room and an unencrypted one hold 30 messages
    /// each, read to the newest, the newest 5 kept. With the setting on, the run evicts the unencrypted room's two
    /// oldest pages and leaves every encrypted message in place; with encrypted history evictable, the encrypted
    /// room loses the same two pages.
    @Test(arguments: [EncryptedHistoryRetention.keptAll, .evictable])
    func encryptedRoomsAreEvictedOnlyWhileEncryptedHistoryIsEvictable(_ retention: EncryptedHistoryRetention) async throws {
        // Arrange
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(10))
        let encrypted = try RoomId("!sealed:example.org")
        let plain = try RoomId("!plain:example.org")
        try await store.join(encrypted)
        try await store.join(plain)
        try await store.markEncrypted(encrypted)
        let sealedHistory = try await store.history(30, prefix: "s", in: encrypted)
        let plainHistory = try await store.history(30, prefix: "p", in: plain)
        try await store.read(upTo: sealedHistory[29], in: encrypted)
        try await store.read(upTo: plainHistory[29], in: plain)
        try await store.endGapWork()
        try await store.setEncryptedHistory(retention)

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 5)))
        let sealedPlaced = try await store.main(of: encrypted).compactMap(\.event)
        let plainPlaced = try await store.main(of: plain).compactMap(\.event)

        // Assert
        let expectedSealed = retention == .keptAll ? sealedHistory.map(\.rawValue) : sealedHistory[20...].map(\.rawValue)
        #expect(sealedPlaced == expectedSealed)
        #expect(plainPlaced == plainHistory[20...].map(\.rawValue))
        await store.release()
    }

    /// DC 16 "Ranges": a range never reaches past the user's read position, so unread counts never change. 60
    /// messages, the account's receipt at the 26th, the newest 5 kept: only the two pages wholly before the read
    /// position's page leave (the next page boundary past them, on the 31st, is beyond the receipt), the room's
    /// unread rows are exactly what they were, and every message from the 21st on stays placed.
    @Test func evictionNeverReachesPastTheReadPosition() async throws {
        // Arrange
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(10))
        let room = try RoomId("!unread:example.org")
        try await store.join(room)
        let history = try await store.history(60, prefix: "r", in: room)
        try await store.read(upTo: history[25], in: room)
        try await store.endGapWork()
        let unreadBefore = try await store.unread(of: room)

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 5)))
        let placed = try await store.main(of: room).compactMap(\.event)
        let unreadAfter = try await store.unread(of: room)

        // Assert
        #expect(placed == history[20...].map(\.rawValue))
        #expect(unreadAfter == unreadBefore)
        #expect(unreadBefore.contains { $0.unread == 34 })
        await store.release()
    }

    /// DC 11.4 under eviction, over pages of 5: a thread's read position follows only its own and unthreaded receipts,
    /// so the account's `thread_id: main` receipt at the newest message lets eviction take pages after the thread's
    /// position (its receipt at `$t1`, the second event) and put a gap there. History: the thread's root and `$t1`, 8
    /// messages, then `$m10`, the thread's unread `$t2` and 8 more messages, after a gap when the second sync batch is
    /// limited. The thread row kept the later gap, or none; after the eviction its oldest gap after the position is the
    /// eviction's, so the rows are counted again with it and the projection audit finds no room whose counts differ
    /// from a rebuild.
    @Test(arguments: [LimitedFlag.limited, .notLimited])
    func evictionGapAfterAThreadsPositionIsCountedInTheThreadsRow(_ second: LimitedFlag) async throws {
        // Arrange
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(5))
        let room = try RoomId("!threaded:example.org")
        try await store.join(room)
        let first =
            [TestEvent.message("$root", body: "root", at: 1_700_000_100_000), .threadReply("$t1", root: "$root", body: "t1", at: 1_700_000_100_001)]
            + (2..<10).map { TestEvent.message("$m\($0)", body: "m\($0)", at: 1_700_000_100_000 + Int64($0)) }
        let later =
            [TestEvent.message("$m10", body: "m10", at: 1_700_000_100_010), .threadReply("$t2", root: "$root", body: "t2", at: 1_700_000_100_011)]
            + (12..<20).map { TestEvent.message("$m\($0)", body: "m\($0)", at: 1_700_000_100_000 + Int64($0)) }
        try await store.syncBatches(first, prefix: "e", in: room)
        try await store.syncBatches(later, prefix: "l", in: room, firstLimited: second)
        try await store.read(upTo: try EventId("$t1"), in: room, threadID: "$root")
        try await store.read(upTo: try EventId("$m19"), in: room, threadID: "main")
        try await store.endGapWork()
        let auditBefore = try await store.audit([room])
        let unreadBefore = try await store.unread(of: room)

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 5)))
        let main = try await store.main(of: room)
        let afterThread = try #require(main.firstIndex { $0.event == "$t1" }.map { main.index(after: $0) })
        let evictionGap = try #require(main[afterThread].gap)

        // Assert
        #expect(try await store.gap(evictionGap)?.cause == GapCause.eviction.rawValue)
        #expect(main.contains { $0.event == "$t2" })
        #expect(auditBefore.isEmpty)
        #expect(try await store.audit([room]).map { "\($0.projection)" } == [])
        #expect(try await store.unread(of: room).map(\.unread) == unreadBefore.map(\.unread))
        await store.release()
    }

    /// DC 16 "rooms not opened for 30 days" under the production window, over pages of 5: three rooms of 15 read
    /// messages, one opened 10 days before the homeserver's now, one opened 40 days before, one never opened. The run
    /// evicts the stale room and the never-opened one down to their newest page boundary past the kept 3 (the newest
    /// page of 5 stays), and leaves the recently opened room whole.
    @Test func roomsOpenedWithinThirtyDaysAreNeverEvicted() async throws {
        // Arrange
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(5))
        let now: Int64 = 1_800_000_000_000
        let day: Int64 = 86_400_000
        let recent = try RoomId("!recent:example.org")
        let stale = try RoomId("!stale:example.org")
        let never = try RoomId("!never:example.org")
        var histories: [RoomId: [EventId]] = [:]
        for (room, prefix) in [(recent, "n"), (stale, "o"), (never, "v")] {
            try await store.join(room)
            let history = try await store.history(15, prefix: prefix, in: room)
            try await store.read(upTo: history[14], in: room)
            histories[room] = history
        }
        try await store.endGapWork()
        try await store.opened(recent, atMilliseconds: now - 10 * day)
        try await store.opened(stale, atMilliseconds: now - 40 * day)
        let small = CompactionStore.policy(kept: 3)
        let policy = CompactionPolicy(
            keptNewestEvents: small.keptNewestEvents, evictableRooms: CompactionPolicy.standard.evictableRooms, budget: small.budget,
            periodCommits: small.periodCommits, eventsPerChunk: small.eventsPerChunk, rowsPerChunk: small.rowsPerChunk,
            negativeFetchCommits: small.negativeFetchCommits)

        // Act
        try await store.drain(store.job(policy: policy, now: ServerInstant(milliseconds: now)))
        let recentPlaced = try await store.main(of: recent).compactMap(\.event)
        let stalePlaced = try await store.main(of: stale).compactMap(\.event)
        let neverPlaced = try await store.main(of: never).compactMap(\.event)

        // Assert
        #expect(policy.evictableRooms == .notOpenedWithin(.seconds(30 * 86_400)))
        #expect(recentPlaced == histories[recent]?.map(\.rawValue))
        #expect(stalePlaced == histories[stale]?[10...].map(\.rawValue))
        #expect(neverPlaced == histories[never]?[10...].map(\.rawValue))
        await store.release()
    }

    /// DC 16 "Pins": every event joined by a relation to an event that stays keeps its row, in either direction and
    /// through other evicted events. 30 messages, the newest 5 kept; `$c5` is evicted but a kept reaction of the
    /// account (`$c27`) targets it, and Alice's evicted reaction `$c12` targets `$c5` too. Both leave the timeline and keep their rows,
    /// both relation rows and the aggregate on `$c5` stay, and nothing derived names a deleted row; an unrelated
    /// evicted message loses its row.
    @Test func evictedEventsRelatedToKeptEventsKeepTheirRows() async throws {
        // Arrange
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(10))
        let room = try RoomId("!pins:example.org")
        try await store.join(room)
        var events = (0..<30).map { TestEvent.message("$c\($0)", body: "c word\($0)", at: 1_700_000_100_000 + Int64($0)) }
        events[12] = TestEvent.reaction("$c12", to: "$c5", at: 1_700_000_100_012)
        events[27] = TestEvent(
            id: "$c27", sender: CompactionStore.me, type: "m.reaction",
            content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"$c5","key":"👍"}}"#, timestamp: 1_700_000_100_027)
        try await store.syncBatches(events, prefix: "c", in: room)
        try await store.read(upTo: try EventId("$c29"), in: room)
        try await store.endGapWork()
        let target = try EventId("$c5")
        let evictedReaction = try EventId("$c12")
        let reactionsBefore = try await store.reactions(on: target)

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 5)))
        let placed = Set(try await store.main(of: room).compactMap(\.event))

        // Assert
        #expect(reactionsBefore == 2)
        #expect(!placed.contains(target.rawValue))
        #expect(!placed.contains(evictedReaction.rawValue))
        #expect(placed.contains("$c27"))
        #expect(try await store.isStored(target))
        #expect(try await store.isStored(evictedReaction))
        #expect(!(try await store.isStored(try EventId("$c6"))))
        #expect(try await store.count(.relations) == 2)
        #expect(try await store.reactions(on: target) == 2)
        #expect(try await store.count(.orphanDerivedRows) == 0)
        await store.release()
    }

    /// DC 16 "Deleted rows": `event_nid` has no `AUTOINCREMENT`, so the row of the greatest integer stays. A limited
    /// sync places 20 messages behind a gap and a back-pagination page brings the 10 older ones, which get the
    /// greatest integers; eviction (the newest 5 kept, candidates pruned) removes those 10 and the next 10. The
    /// greatest integer's row is still interned afterwards, and an event that arrives next is interned above every
    /// integer handed out before.
    @Test func theGreatestEventIntegerIsNeverHandedOutAgain() async throws {
        // Arrange
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(10))
        let room = try RoomId("!greatest:example.org")
        try await store.join(room)
        let live = (10..<30).map { TestEvent.message("$g\($0)", body: "g word\($0)", at: 1_700_000_100_000 + Int64($0)) }
        try await store.syncBatches(live, prefix: "g", in: room, firstLimited: .limited)
        let gap = try #require(try await store.main(of: room).first?.gap)
        let older = (0..<10).reversed().map { TestEvent.message("$g\($0)", body: "g word\($0)", at: 1_700_000_100_000 + Int64($0)) }
        _ = try await store.page(older, into: GapID(gap), end: "g-back", in: room)
        try await store.read(upTo: try EventId("$g29"), in: room)
        try await store.endGapWork()
        try await store.pruneCandidates()
        let greatest = try await store.count(.maxEventNid)
        let paginated = try #require(try await store.nid(of: try EventId("$g0")))
        let liveNewest = try #require(try await store.nid(of: try EventId("$g29")))

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 5)))
        let greatestAfterEviction = try await store.count(.maxEventNid)
        let placed = try await store.main(of: room).compactMap(\.event)
        try await store.syncBatches([TestEvent.message("$g30", body: "g word30", at: 1_700_000_100_030)], prefix: "n", in: room)
        let next = try #require(try await store.nid(of: try EventId("$g30")))

        // Assert
        #expect(paginated.value > liveNewest.value)
        #expect(placed == (20..<30).map { "$g\($0)" })
        #expect(greatestAfterEviction == greatest)
        #expect(next.value > greatest)
        await store.release()
    }
}
