import FabricCore
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

@Suite(.scratchDirectory)
struct StoreCensusTests {
    /// Each live subscription counts once and its deinit takes it out, so dropping every subscriber returns the feed's
    /// count to where it was.
    @Test func feedSubscriptionsCountUntilTheyAreReleased() throws {
        let census = ResourceCensus.standalone()
        let feed = ChangeFeed(census: census)
        let before = census.snapshot()
        var subscriptions = [feed.subscribe([.timeline]), feed.subscribe([.summary]), feed.subscribeToEveryCommit()]
        let subscribed = census.snapshot()[.live(CensusName("feed.subscribers"))]

        subscriptions.removeAll()

        #expect(subscribed == 3)
        #expect(subscriptions.isEmpty)
        #expect(try census.snapshot().difference(from: before).isEmpty)
    }

    /// Three committed rows move only their table, by exactly three (a commit's bookkeeping updates rows and adds none),
    /// and allowing that exact delta leaves nothing; an allowance of another delta still reports the table.
    @Test func rowCensusNamesTheTableThatGrewByItsExactDelta() async throws {
        let fixture = try StoreFixture.fresh()
        let writer = try await fixture.writer()
        let readers = try fixture.readers()
        let before = try await StoreRowCensus.rows(of: readers)

        for index in 0..<3 {
            try await writer.insertProbe(label: "row \(index)")
        }
        let after = try await StoreRowCensus.rows(of: readers)

        let difference = after.difference(from: before)
        let grown = TableRowMove(table: "probe_item", before: 0, after: 3)
        #expect(difference.moves == [grown])
        #expect(difference.excluding(["probe_item": 3]).isEmpty)
        #expect(difference.excluding(["probe_item": 2]) == [grown])
    }

    /// The last commit queues a checkpoint. Closing the database must drain it and close both connections.
    @Test func closingASharedDatabaseClosesItsWriterAndCheckpointConnectionsWhileItIsReferenced() async throws {
        let url = try TestScratch.newFolder(named: "shared").appending(path: "registry.sqlite", directoryHint: .notDirectory)
        let database = try await SharedDatabase.open(
            url, kind: .registry, modules: try SchemaModuleSet([NoteModule.self]), profile: .host,
            checkpoints: .passive(after: try CheckpointThreshold(frames: 1))
        ).database
        let opened = try HeldDescriptors.held(on: url).writable
        try await database.write { txn throws(StoreFailure) in try txn.execute(TestNoteSQL.insert, "before the close") }

        await database.close()
        let later: Void? = try? await database.write { txn throws(StoreFailure) in try txn.execute(TestNoteSQL.insert, "after the close") }

        #expect(opened > 0)
        #expect(try HeldDescriptors.held(on: url).modes.isEmpty)
        #expect(later == nil)
    }
}
