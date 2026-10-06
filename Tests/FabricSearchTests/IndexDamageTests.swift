import FabricCore
import FabricSearch
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// FTS5 damage degrades search and nothing else (DC failure table, 14.8): with a flipped byte in FTS5's structure
/// record, the writes that carry messages still commit, the damage requests the rebuild in the same transaction,
/// and the rebuild brings every message back.
@Suite(.serialized, .scratchDirectory)
struct IndexDamageTests {
    /// The room every test uses.
    static let room = TestIDs.room("damage")
    /// Messages stored before the damage.
    static let messageCount = 300

    /// A new message stored after the damage commits: it waits as `search_pending(retry)`, the coverage counts
    /// it pending, the rebuild is requested, and after the drain every message is found again.
    @Test func newMessageAfterFlippedStructureByteCommitsPendingAndRequestsRebuild() async throws {
        // Arrange
        let damaged = try await Self.damagedStore(.drained)
        let late = TestEvent.text("late", "november arrives late", at: 2_000_000)

        // Act
        try await damaged.store([late], in: Self.room)
        let rows = try await IndexRows.read(damaged, room: Self.room)
        let requested = try await damaged.read { snapshot throws(StoreFailure) in
            try SearchVerificationJob.requestedRebuilds(in: snapshot)
        }
        let report = try await damaged.drain()
        let november = try await damaged.searchAll("november")
        let common = try await damaged.searchAll("common")
        let after = try await IndexRows.read(damaged, room: Self.room)

        // Assert
        #expect(rows.documents == Int64(Self.messageCount))
        #expect(rows.pending == [3: 1])
        #expect(rows.coverage == CoverageRow(indexed: Int64(Self.messageCount), pending: 1, undecryptable: 0, unindexable: 0, reach: 1))
        #expect(requested == [.messageIndex])
        #expect(report.contains(SearchVerificationJob.name))
        #expect(november.map(\.event) == [late.id])
        #expect(common.count == Self.messageCount)
        #expect(after.documents == Int64(Self.messageCount + 1))
        #expect(after.pending.isEmpty)
        await damaged.close()
    }

    /// A redaction after the damage commits and still removes the redacted message's document inline
    /// (SEARCH-04); the rebuild is requested and, after the drain, the redacted message is never found.
    @Test func redactionAfterFlippedStructureByteRemovesDocumentInline() async throws {
        // Arrange
        let damaged = try await Self.damagedStore(.drained)
        let target = Self.messages()[7]

        // Act
        try await damaged.redact(target, in: Self.room)
        let rows = try await IndexRows.read(damaged, room: Self.room)
        let requested = try await damaged.read { snapshot throws(StoreFailure) in
            try SearchVerificationJob.requestedRebuilds(in: snapshot)
        }
        _ = try await damaged.drain()
        let common = try await damaged.searchAll("common")

        // Assert
        #expect(rows.documents == Int64(Self.messageCount - 1))
        #expect(rows.coverage?.indexed == Int64(Self.messageCount - 1))
        #expect(requested == [.messageIndex])
        #expect(common.count == Self.messageCount - 1)
        #expect(!common.map(\.event).contains(target.id))
        await damaged.close()
    }

    /// Messages left for the `searchIndex` job when the damage happens: the job's failing chunk requests the
    /// rebuild instead of backing off, the job yields to it, and the same drain ends with every message indexed.
    @Test func pendingBackfillAfterFlippedStructureByteRequestsRebuildAndDrainsToFullIndex() async throws {
        // Arrange
        let damaged = try await Self.damagedStore(.pending)
        let before = try await IndexRows.read(damaged, room: Self.room)

        // Act
        let report = try await damaged.drain()
        let after = try await IndexRows.read(damaged, room: Self.room)
        let common = try await damaged.searchAll("common")

        // Assert
        #expect(before.pending == [1: Int64(Self.messageCount - 64)])
        #expect(report.contains(SearchVerificationJob.name))
        #expect(after.documents == Int64(Self.messageCount))
        #expect(after.pending.isEmpty)
        #expect(common.count == Self.messageCount)
        await damaged.close()
    }

    /// A room rebuild (the step `sync.repairRoom` and the audit repair run) after the damage commits: the room's
    /// events wait as `search_pending(retry)` with matching coverage, so the audit finds no mismatch, the rebuild
    /// is requested, and after the drain every message is found again.
    @Test func roomRebuildAfterFlippedStructureByteCommitsPendingAndRequestsRebuild() async throws {
        // Arrange
        let damaged = try await Self.damagedStore(.drained)
        let index = SearchIndex(
            ownUser: SearchStore.alice, plaintext: damaged.plaintext, clock: FixedSearchReceiveClock(SearchStore.receiveLimit))

        // Act
        try await damaged.write { txn throws(StoreFailure) in
            try index.rebuild(.room(Self.room), in: &txn)
        }
        let rows = try await IndexRows.read(damaged, room: Self.room)
        let requested = try await damaged.read { snapshot throws(StoreFailure) in
            try SearchVerificationJob.requestedRebuilds(in: snapshot)
        }
        let audit = try await damaged.audit([Self.room])
        let report = try await damaged.drain()
        let common = try await damaged.searchAll("common")
        let after = try await IndexRows.read(damaged, room: Self.room)

        // Assert
        #expect(rows.documents == 0)
        #expect(rows.pending == [3: Int64(Self.messageCount)])
        #expect(rows.coverage == CoverageRow(indexed: 0, pending: Int64(Self.messageCount), undecryptable: 0, unindexable: 0, reach: 1))
        #expect(requested == [.messageIndex])
        #expect(audit.mismatches.isEmpty)
        #expect(report.contains(SearchVerificationJob.name))
        #expect(common.count == Self.messageCount)
        #expect(after.documents == Int64(Self.messageCount))
        #expect(after.pending.isEmpty)
        await damaged.close()
    }

    /// `messageCount` messages, each holding "common" and its own number.
    static func messages() -> [TestEvent] {
        (0..<messageCount).map { TestEvent.text("m\($0)", "common word number\($0)", at: Int64(1_000_000 + $0 * 1_000)) }
    }

    /// A store holding `messages()` stored in one transaction and left as `state` says, closed, its FTS5
    /// structure record flipped, and opened again.
    static func damagedStore(_ state: IndexState) async throws -> SearchStore {
        let store = try await SearchStore.make(named: "damage")
        try await store.store(messages(), in: room)
        switch state {
        case .drained: _ = try await store.drain()
        case .pending: break
        }
        let root = store.root
        await store.close()
        try await StoreSurgery.flipStructureByte(root: root)
        return try await SearchStore.open(root: root)
    }
}

/// How far the index got before the damage.
enum IndexState: Sendable {
    /// The job drained every message.
    case drained
    /// The messages over the inline budget still wait for the job.
    case pending
}
