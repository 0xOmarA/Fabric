import FabricCore
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The reader's refused hits (search seam section 5): the writer plans each from what the store holds now and
/// removes the records nothing in the store vouches for any more.
@Suite(.scratchDirectory)
struct SearchFileRepairTests {
    /// The room.
    static let room = TestIDs.room("repair")

    /// Three refused hits: one whose record is stale (its event was edited after the record was written, with no drain
    /// since), one evicted with a kept row, one evicted without a kept row. After the repair the first holds the edited
    /// text, the second stays, the third is gone. Fails if the repair removes what a kept row vouches for, or keeps
    /// what nothing vouches for (the deliberate mistake: unvouched records skipped).
    @Test func refusedHitsAreRepairedFromTheStore() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let stale = TestEvent.text("repair-stale", "old wording", at: 1_700_000_000_000)
        let edit = TestEvent.edit("repair-edit", of: stale, body: "new wording", at: 1_700_000_100_000)
        let kept = TestEvent.text("repair-kept", "vouched words", at: 1_600_000_000_000)
        let orphan = TestEvent.text("repair-orphan", "orphaned words", at: 1_600_000_001_000)
        try await harness.receive([stale, kept, orphan], in: Self.room)
        try await harness.evict(kept, in: Self.room, releasingNumber: false)
        try await harness.evict(orphan, in: Self.room, releasingNumber: false)
        try await harness.store.write { txn throws(StoreFailure) in
            try SearchKeptRows.keep(kept.id, room: try txn.intern(Self.room), version: [1], in: &txn)
        }
        try await harness.store.edit(stale, with: edit, in: Self.room)

        // Act
        let counts = try await harness.live.repair(refused: [stale.id, kept.id, orphan.id])

        // Assert
        #expect(try await harness.record(stale)?.text == "new wording")
        #expect(try await harness.record(kept)?.text == "vouched words")
        #expect(try await harness.record(orphan) == nil)
        #expect(try await harness.events(withWord: "orphaned").isEmpty)
        #expect(counts.replaced == 1)
        #expect(counts.removed == 1)
        await harness.close()
    }
}
