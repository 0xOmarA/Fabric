import FabricCore
import FabricJSON
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// The `SearchIndex` projection (DC 14.4): inline indexing under the cap, deferral to the job, edits,
/// redactions, eviction, coverage, and incremental results equal to a rebuild (BB-A9).
@Suite(.serialized, .scratchDirectory)
struct SearchIndexTests {
    /// The room most tests use.
    static let room = TestIDs.room("main")

    /// A live batch indexes its messages in its own transaction (C95): right after the commit, a query finds each
    /// of them, the room's coverage counts three indexed documents, and nothing waits for the job.
    @Test func liveBatchIsSearchableInTheTransactionThatStoredIt() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let events = [
            TestEvent.text("a", "the quick brown fox", at: 1_000), TestEvent.text("b", "jumps over the lazy dog", at: 2_000),
            TestEvent.text("c", "pack my box with five dozen jugs", at: 3_000),
        ]

        // Act
        try await store.store(events, in: Self.room)
        let fox = try await store.search("brown fox")
        let dozen = try await store.search("dozen")
        let rows = try await IndexRows.read(store, room: Self.room)

        // Assert
        #expect(fox.hits.map(\.event) == [TestIDs.event("a")])
        #expect(dozen.hits.map(\.event) == [TestIDs.event("c")])
        #expect(rows.documents == 3)
        #expect(rows.pending.isEmpty)
        #expect(rows.coverage == CoverageRow(indexed: 3, pending: 0, undecryptable: 0, unindexable: 0, reach: 1))
        await store.close()
    }

    /// The index holds a message's words only as blind tokens (DC 14.3: no message text on disk as plain search terms):
    /// the message is found by its words through the query path, which hashes them the same way, while FTS5 asked for
    /// either word as it is written matches nothing.
    ///
    /// Breakage (third test-strength audit, A10): the index and its queries both switched to plain terms still find the
    /// message, and every word of every message, encrypted conversations included, sits in clear in the FTS5 tables;
    /// FTS5 stores its terms prefix-compressed, so a scan of the file's bytes alone misses it.
    @Test func wordsAreIndexedOnlyAsBlindTokens() async throws {
        // Arrange
        let store = try await SearchStore.make()

        // Act
        try await store.store([TestEvent.text("z", "zebra crossing", at: 1_000)], in: Self.room)
        let found = try await store.search("zebra")
        let plain = try await store.read { snapshot throws(StoreFailure) in
            [
                try snapshot.query(PlainMatchQuery.count, "\"zebra\"").first ?? -1,
                try snapshot.query(PlainMatchQuery.count, "\"crossing\"").first ?? -1,
            ]
        }

        // Assert
        #expect(found.hits.map(\.event) == [TestIDs.event("z")])
        #expect(plain == [0, 0])
        await store.close()
    }

    /// A transaction indexes at most 64 documents inline (DC 14.4): a batch of 100 leaves 36 `overBudget` rows,
    /// which the `searchIndex` job drains; afterwards all 100 are found and none is pending.
    @Test func batchOverTheInlineCapIsFinishedByTheJob() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let events = (0..<100).map { TestEvent.text("m\($0)", "common word number\($0)", at: Int64(10_000 + $0)) }

        // Act
        try await store.store(events, in: Self.room)
        let before = try await IndexRows.read(store, room: Self.room)
        let report = try await store.drain()
        let after = try await IndexRows.read(store, room: Self.room)
        let hits = try await store.searchAll("common")

        // Assert
        #expect(before.pending == [1: 36])
        #expect(before.coverage == CoverageRow(indexed: 64, pending: 36, undecryptable: 0, unindexable: 0, reach: 1))
        #expect(report.contains(SearchIndexJob.name))
        #expect(after.pending.isEmpty)
        #expect(after.coverage == CoverageRow(indexed: 100, pending: 0, undecryptable: 0, unindexable: 0, reach: 1))
        #expect(hits.count == 100)
        #expect(hits.map(\.key) == hits.map(\.key).sorted(by: >))
        await store.close()
    }

    /// DC 14.4: the back-fill's chunk is 200 documents in production, and a chunk composed smaller than one document
    /// takes one, so every chunk of a drain makes progress.
    @Test func theBackFillChunkIsTwoHundredDocumentsAndNeverFewerThanOne() {
        // Arrange
        let requested = [0, -5, 1, 20]

        // Act
        let chunks = requested.map { SearchIndexChunk(documents: $0).documents }

        // Assert
        #expect(SearchIndexChunk.standard.documents == 200)
        #expect(chunks == [1, 1, 1, 20])
    }

    /// An edit replaces the original's indexed text (DC 14.2, SEARCH-04): after the edit only the new words find
    /// the original, under the original's event ID and document key, and the edit event itself is never a hit.
    @Test func editReplacesTheOriginalsTextAndKeepsItsKey() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let original = TestEvent.text("orig", "alpha beta", at: 5_000)
        try await store.store([original], in: Self.room)
        let before = try await store.search("alpha")

        // Act
        try await store.edit(original, with: TestEvent.edit("fix", of: original, body: "gamma delta", at: 6_000), in: Self.room)
        let old = try await store.search("alpha")
        let new = try await store.search("gamma")

        // Assert
        #expect(old.hits.isEmpty)
        #expect(new.hits.map(\.event) == [original.id])
        #expect(new.hits.first?.key == before.hits.first?.key)
        #expect(try await IndexRows.read(store, room: Self.room).documents == 1)
        await store.close()
    }

    /// A redaction and an eviction delete the document inline (SEARCH-04): neither event is found afterwards and
    /// the room counts no document.
    @Test func redactionAndEvictionRemoveDocumentsInline() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let secret = TestEvent.text("secret", "launch codes", at: 1_000)
        let old = TestEvent.text("old", "launch window", at: 2_000)
        try await store.store([secret, old], in: Self.room)

        // Act
        try await store.redact(secret, in: Self.room)
        try await store.evict(old, in: Self.room)
        let hits = try await store.search("launch")
        let rows = try await IndexRows.read(store, room: Self.room)

        // Assert
        #expect(hits.hits.isEmpty)
        #expect(rows.documents == 0)
        #expect(rows.coverage?.indexed == 0)
        await store.close()
    }

    /// A malformed message and a message without text count as unindexable, never as searchable or lost (C96);
    /// coverage reports them.
    @Test func malformedAndTextlessMessagesCountAsUnindexable() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let events = [
            TestEvent.malformed("bad", at: 1_000),
            TestEvent(id: TestIDs.event("blank"), type: "m.room.message", timestamp: 2_000, content: ["msgtype": "m.text", "body": "   "]),
            TestEvent.text("fine", "fine words", at: 3_000),
        ]

        // Act
        try await store.store(events, in: Self.room)
        let coverage = try await store.coverage(of: Self.room)
        let rows = try await IndexRows.read(store, room: Self.room)

        // Assert
        #expect(coverage == SearchCoverage(history: .gapsRemain, waitingForKeys: 0, indexing: 0, unindexable: 2))
        #expect(rows.coverage == CoverageRow(indexed: 1, pending: 0, undecryptable: 0, unindexable: 2, reach: 1))
        await store.close()
    }

    /// Coverage follows the room's top item (DC 14.4): a gap is `gapsRemain`, the room-start boundary
    /// `reachesRoomStart`, the visibility boundary `reachesVisibilityLimit`.
    @Test func coverageReachFollowsTheTopItem() async throws {
        // Arrange
        let store = try await SearchStore.make()
        try await store.store([TestEvent.text("one", "hello", at: 1_000)], in: Self.room)

        // Act
        try await store.setTop(.gap, of: Self.room)
        let gap = try await store.coverage(of: Self.room)?.history
        try await store.setTop(.roomStart, of: Self.room)
        let start = try await store.coverage(of: Self.room)?.history
        try await store.setTop(.visibilityLimit, of: Self.room)
        let limit = try await store.coverage(of: Self.room)?.history

        // Assert
        #expect(gap == .gapsRemain)
        #expect(start == .reachesRoomStart)
        #expect(limit == .reachesVisibilityLimit)
        await store.close()
    }

    /// A forged future `origin_server_ts` is clamped to the receive limit (DC 14.3): the forged message sorts
    /// with the newest real one instead of above everything sent later.
    @Test func forgedFutureTimestampIsClampedToTheReceiveLimit() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let limit = SearchStore.receiveLimit.milliseconds
        let forged = TestEvent.text("forged", "pin me", at: limit + 50 * 365 * 86_400_000)
        let real = TestEvent.text("real", "pin me", at: limit - 1)

        // Act
        try await store.store([forged, real], in: Self.room)
        let hits = try await store.search("pin me")

        // Assert
        #expect(hits.hits.map(\.key.milliseconds) == [limit, limit - 1])
        await store.close()
    }

    /// After inline indexing, deferral, edits, redactions, decryptions and job drains, the stored rows equal what a
    /// rebuild from primary data computes (BB-A9 for `SearchIndex`).
    @Test func incrementalIndexEqualsRebuild() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let original = TestEvent.text("o", "first draft", at: 1_000)
        let hidden = TestEvent.encrypted("e", at: 2_000)
        let gone = TestEvent.text("g", "doomed", at: 3_000)
        let bulk = (0..<70).map { TestEvent.text("b\($0)", "bulk \($0)", at: Int64(4_000 + $0)) }
        try await store.store([original, hidden, gone, TestEvent.malformed("bad", at: 3_500)] + bulk, in: Self.room)
        try await store.setTop(.gap, of: Self.room)

        // Act
        try await store.edit(original, with: TestEvent.edit("o2", of: original, body: "second draft", at: 5_000), in: Self.room)
        try await store.redact(gone, in: Self.room)
        let midway = try await store.audit([Self.room])
        try await store.decrypt(hidden, in: Self.room, content: ["msgtype": "m.text", "body": "now readable"])
        _ = try await store.drain()
        let report = try await store.audit([Self.room])

        // Assert
        #expect(midway.mismatches.isEmpty)
        #expect(report.mismatches.isEmpty)
        #expect(try await store.search("readable").hits.map(\.event) == [hidden.id])
        await store.close()
    }

    /// N28F-14: a message no key will ever decrypt (EI's damaged or reused-index message) counts with the never-readable
    /// messages, not with those waiting for their keys, so search never says it "can't be read yet" while its conversation
    /// says "Damaged"; one still waiting stays waiting, and the index agrees with a rebuild.
    @Test func aDamagedMessageCountsAsNeverReadableNotAsWaiting() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let damaged = TestEvent.encrypted("damaged", at: 1_000)
        let waiting = TestEvent.encrypted("waiting", at: 2_000)
        try await store.store([damaged, waiting], in: Self.room)
        _ = try await store.drain()
        let before = try await store.coverage(of: Self.room)

        // Act
        try await store.damage(damaged, in: Self.room)
        _ = try await store.drain()
        let after = try await store.coverage(of: Self.room)
        let report = try await store.audit([Self.room])
        await store.close()

        // Assert
        #expect(before?.waitingForKeys == 2)
        #expect(after?.waitingForKeys == 1, "\(String(describing: after))")
        #expect(after?.unindexable == 1, "\(String(describing: after))")
        #expect(report.mismatches.isEmpty, "\(report.mismatches)")
    }

    /// Law 11: storing one message in a room of 600 indexed messages costs the index exactly the work it costs in a
    /// room of 30 (counted in SQLite virtual-machine steps, so the check is exact in every build). Any statement that
    /// reads the room's rows adds at least one step per row, so a read of the room shows as 570 steps or more, and a
    /// read capped anywhere between the two sizes still differs.
    @Test func oneNewMessageCostsTheSameIndexWorkInLargeAndSmallRooms() async throws {
        // Arrange
        let small = try await SearchStore.make(named: "small")
        let large = try await SearchStore.make(named: "large")
        let smallRoom = TestIDs.room("small")
        let largeRoom = TestIDs.room("large")
        try await small.store((0..<30).map { TestEvent.text("s\($0)", "steady words \($0)", at: Int64(1_000 + $0)) }, in: smallRoom, perTransaction: 60)
        try await large.store(
            (0..<600).map { TestEvent.text("l\($0)", "steady words \($0)", at: Int64(1_000 + $0)) }, in: largeRoom, perTransaction: 60)

        // Act
        let smallSteps = try await small.projectionSteps(storing: TestEvent.text("new", "fresh steady words", at: 9_000), in: smallRoom)
        let largeSteps = try await large.projectionSteps(storing: TestEvent.text("new", "fresh steady words", at: 9_000), in: largeRoom)

        // Assert
        #expect(smallSteps > 0)
        #expect(largeSteps == smallSteps)
        await small.close()
        await large.close()
    }

    /// DC 14.7: after a search, only the searched rooms whose stored history does not reach the start get a
    /// `searchBackfill` mark naming the room, for FabricSync's `gapPrefetch` to page back.
    @Test func searchedRoomsWithGapsLeaveBackfillMarks() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let gappy = TestIDs.room("gappy")
        let complete = TestIDs.room("complete")
        try await store.store([TestEvent.text("g", "search me", at: 1_000)], in: gappy)
        try await store.store([TestEvent.text("c", "search me", at: 2_000)], in: complete)
        try await store.setTop(.gap, of: gappy)
        try await store.setTop(.roomStart, of: complete)
        let page = try await store.search("search me")

        // Act
        let marked = try await store.write { txn throws(StoreFailure) in try SearchBackfill.markSearched(page.coverage, in: &txn) }
        let marks = try await store.read { snapshot throws(StoreFailure) in try JobMarks.next(job: SearchBackfill.job, limit: 10, in: snapshot) }

        // Assert
        #expect(marked == [gappy])
        #expect(marks.map(\.item) == [Array(gappy.rawValue.utf8)])
        await store.close()
    }

    /// The idle FTS merge step (DC 14.4) leaves every document findable.
    @Test func mergeStepKeepsEveryDocumentFindable() async throws {
        // Arrange
        let store = try await SearchStore.make()
        try await store.store((0..<200).map { TestEvent.text("m\($0)", "merge target \($0)", at: Int64(1_000 + $0)) }, in: Self.room, perTransaction: 20)
        _ = try await store.drain()

        // Act
        _ = try await store.write { txn throws(StoreFailure) in try SearchCompaction.mergeStep(in: &txn) }
        let hits = try await store.searchAll("merge target")

        // Assert
        #expect(hits.count == 200)
        await store.close()
    }
}
