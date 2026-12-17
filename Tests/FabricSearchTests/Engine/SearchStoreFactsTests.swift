import FabricCore
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Testing

@Suite(.scratchDirectory)
struct SearchStoreFactsTests {
    /// A first acquisition may skip an empty move only. An opening counts even in a room without messages.
    @Test(arguments: [false, true])
    func existingHistoryStillNeedsItsMove(openingOnly: Bool) async throws {
        let store = try await SearchStore.make()
        let room = TestIDs.room("history")
        let first = try await store.write { txn throws(StoreFailure) in try SearchFileGenerations.startNew(in: &txn) }
        if openingOnly {
            try await store.setRoom(room, own: .joined)
            try await store.write { txn throws(StoreFailure) in
                guard case .interned(let nid) = try txn.lookup(room) else { return }
                try txn.execute(testOpenedWrite, Parameters(nid, Int64(12_345)), effect: .bookkeeping)
            }
        } else {
            try await store.store([TestEvent.text("first", "old message", at: 42)], in: room)
        }

        try await store.write { txn throws(StoreFailure) in try SearchMoveMirror.finishIfEmpty(first.salt, in: &txn) }
        let moved = try await store.read { snapshot throws(StoreFailure) in try SearchMoveMirror.moved(in: snapshot) }
        await store.close()

        #expect(moved == nil)
    }

    /// Completing the current file wakes an open search even on a quiet account. A replaced file can neither
    /// advertise completion nor wake the page. Starting a new file clears the previous mirror.
    @Test func theMoveIsMirroredForTheCurrentFileOnly() async throws {
        let store = try await SearchStore.make()
        let first = try await store.write { txn throws(StoreFailure) in try SearchFileGenerations.startNew(in: &txn) }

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
