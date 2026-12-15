import FabricCore
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Testing

/// What the store tells the search file's gate in the readers' snapshot (search-spec-proposal.md#the-search-engine-contract): which
/// conversations have a coverage gap, and whether the current file's move is mirrored as finished.
@Suite(.scratchDirectory)
struct SearchStoreFactsTests {
    /// A conversation with a message eviction took before the file held it (`notInFile`) has a gap; one whose evicted
    /// message the file holds (`current`) has none, nor has one with no kept row. Asked by room and for every
    /// conversation, the answer is the same. Fails if a `current` row counted as a gap (the gate would never cover a
    /// conversation the file holds whole), or if a `notInFile` row did not (the gate would cover a conversation search
    /// cannot reach whole).
    @Test func aGapIsAMessageTheFileNeverHeld() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let rooms = ["held", "gap", "none"].map { TestIDs.room("facts-\($0)") }
        for (index, room) in rooms.enumerated() {
            try await store.store([TestEvent.text("facts-\(index)", "word", at: Int64(index))], in: room)
        }
        try await store.write { txn throws(StoreFailure) in
            for (room, state, event) in [(rooms[0], SearchKeptState.current, "kept-held"), (rooms[1], .notInFile, "kept-gap")] {
                guard case .interned(let nid) = try txn.lookup(room) else {
                    throw .io(code: 1)
                }
                try SearchKeptRows.keep(TestIDs.event(event), room: nid, version: [1], state: state, in: &txn)
            }
        }

        // Act
        let byRoom = try await store.read { snapshot throws(StoreFailure) in try SearchCoverageReading.gaps(among: rooms, in: snapshot) }
        let all = try await store.read { snapshot throws(StoreFailure) in try SearchCoverageReading.gaps(among: nil, in: snapshot) }
        await store.close()

        // Assert
        #expect(byRoom == [rooms[1]])
        #expect(all == [rooms[1]])
    }

    /// Completing the current file wakes an open search even on a quiet account. A replaced file can neither
    /// advertise completion nor wake the page. Starting a new file clears the previous mirror.
    @Test func theMoveIsMirroredForTheCurrentFileOnly() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let first = try await store.write { txn throws(StoreFailure) in try SearchFileGenerations.startNew(in: &txn) }

        // Act
        let recorded = try await store.writer.write(.commandImport(TraceID.random()), context: SearchStore.context) { txn throws(StoreFailure) in
            try SearchMoveMirror.recordMoved(first.salt, in: &txn)
        }
        let afterRecord = try await store.read { snapshot throws(StoreFailure) in try SearchMoveMirror.moved(in: snapshot) }
        let second = try await store.write { txn throws(StoreFailure) in try SearchFileGenerations.startNew(in: &txn) }
        let afterNewFile = try await store.read { snapshot throws(StoreFailure) in try SearchMoveMirror.moved(in: snapshot) }
        let stale = try await store.writer.write(.commandImport(TraceID.random()), context: SearchStore.context) { txn throws(StoreFailure) in
            try SearchMoveMirror.recordMoved(first.salt, in: &txn)
        }
        let afterStale = try await store.read { snapshot throws(StoreFailure) in try SearchMoveMirror.moved(in: snapshot) }
        await store.close()

        // Assert
        #expect(recorded.value)
        #expect(recorded.record.changes == DirtySet([.searchCoverage: [.account]]))
        #expect(afterRecord == first.salt)
        #expect(second.salt != first.salt)
        #expect(afterNewFile == nil)
        #expect(!stale.value)
        #expect(stale.record.changes == DirtySet())
        #expect(afterStale == nil)
    }
}
