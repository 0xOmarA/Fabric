import FabricCore
import FabricJSON
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The writer's part of `search_kept` (DC 3.6, decision 2b of 2026-11-17): a rebuild of the search file deletes the
/// kept rows it cannot match to a record, and an edit of an evicted original is indexed under the version the store
/// keeps for it, whose row then becomes `current`.
@Suite(.scratchDirectory)
struct SearchFileKeptTests {
    /// The conversation with a record.
    static let room = TestIDs.room("kept")
    /// A conversation whose records the rebuilt file does not hold.
    static let lost = TestIDs.room("kept-lost")

    /// After a rebuild that holds only the matched message's record, its kept row stays and every kept row without a
    /// record goes, in chunks smaller than the conversation. Fails if the reconciliation deletes without asking the file
    /// (the deliberate mistake: the recorded keys ignored), or leaves orphans.
    @Test func rebuildDeletesTheKeptRowsWithoutARecord() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let matched = TestEvent.text("kept-matched", "still here", at: 1_700_000_000_000)
        try await harness.receive([matched], in: Self.room)
        let orphans = (0..<5).map { TestIDs.event("kept-orphan-\($0)") }
        let lostOnes = (0..<3).map { TestIDs.event("kept-lost-\($0)") }
        try await harness.store.write { txn throws(StoreFailure) in
            let room = try txn.intern(Self.room)
            let lost = try txn.intern(Self.lost)
            try SearchKeptRows.keep(matched.id, room: room, version: [1, 2, 3], in: &txn)
            for event in orphans {
                try SearchKeptRows.keep(event, room: room, version: [4], in: &txn)
            }
            for event in lostOnes {
                try SearchKeptRows.keep(event, room: lost, version: [5], in: &txn)
            }
        }

        // Act
        let deleted = try await harness.reconcileKept(chunk: 2)

        // Assert
        let facts = try await harness.store.read { txn throws(StoreFailure) in
            try ([matched.id] + orphans + lostOnes).map { event throws(StoreFailure) in try SearchKeptRows.fact(of: event, in: txn) }
        }
        #expect(facts.first ?? nil != nil)
        #expect(facts.dropFirst().allSatisfy { $0 == nil })
        #expect(deleted == 8)
        await harness.close()
    }

    /// An edit of an original eviction took: the relations index marks the original's kept row `replaced` at the edit's
    /// version; the drain indexes the edit's text into the original's record under that version, so the new words find
    /// it and the old ones no longer do, and once the search file holds it durably the row becomes `current`. Fails if
    /// an edit whose original is gone is ignored (the deliberate mistake), which leaves the replaced text findable and
    /// the row `replaced`.
    @Test func editOfAnEvictedOriginalIsIndexedAndConfirmed() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let original = TestEvent.text("evicted-original", "budget is final", at: 1_600_000_000_000)
        let edit = TestEvent.edit("edit-of-evicted", of: original, body: "budget is provisional", at: 1_700_000_000_000)
        try await harness.receive([original], in: Self.room)
        try await harness.evict(original, in: Self.room, releasingNumber: false)
        try await harness.store.write { txn throws(StoreFailure) in
            try SearchKeptRows.keep(original.id, room: try txn.intern(Self.room), version: [7], in: &txn)
        }
        let keyBefore = try #require(try await harness.record(original)).key

        // Act
        try await harness.storeEdit(edit, ofEvicted: original, in: Self.room)
        try await harness.drain()
        try await harness.store.store([TestEvent.text("later", "a later commit", at: 1_700_000_001_000)], in: Self.room)
        let fact = try await harness.store.read { txn throws(StoreFailure) in try SearchKeptRows.fact(of: original.id, in: txn) }

        // Assert
        let record = try #require(try await harness.record(original))
        #expect(record.text == "budget is provisional")
        #expect(record.key == keyBefore)
        #expect(record.version == SearchKeptRows.editVersion(of: edit.id))
        #expect(record.kinds.contains(.edited))
        #expect(try await harness.events(withWord: "provisional") == [original.id.rawValue])
        #expect(try await harness.events(withWord: "final").isEmpty)
        #expect(try await harness.record(edit) == nil)
        #expect(fact?.state == .current)
        #expect(fact?.version == SearchKeptRows.editVersion(of: edit.id))
        await harness.close()
    }
}
