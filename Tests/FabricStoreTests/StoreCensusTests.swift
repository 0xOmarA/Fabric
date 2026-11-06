import FabricCore
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Testing

/// FabricStore's census choke points (backbone 6.4, CR-W13-70): the writer's and readers' SQLite connections and
/// statements, the change feed's subscriptions and the row counts of `StoreRowCensus`. Every count returns to its
/// baseline once the object that held it is gone; each check reads after the operations returned.
@Suite(.scratchDirectory)
struct StoreCensusTests {
    /// The open connections.
    private static let connections = CensusMeasure.live(CensusName("sqlite.connections"))
    /// The live statements.
    private static let statements = CensusMeasure.live(CensusName("sqlite.statements"))

    /// Builds a writer and a pool of two readers counted in `census` and commits once, and returns the census as it stood
    /// while they were alive. The writer is released, which closes its connection on its own queue before `release()`
    /// returns; the readers ran no job, so their actors and connections go with the pool when this returns.
    private static func useStore(_ fixture: StoreFixture, census: ResourceCensus) async throws -> CensusSnapshot {
        let lease = try await fixture.acquirer().acquire(fixture.store, as: .app, wait: .immediate)
        let writer = try FencedWriter(
            store: fixture.store, lease: lease, registry: .empty, sealing: fixture.keys, feed: ChangeFeed(), checkpoints: .manual,
            census: census)
        let readers = try ReaderPool(
            store: fixture.store, connections: ReaderCount(2), profile: .host, sealing: fixture.keys, census: census)
        try await writer.insertProbe(label: "counted")
        let alive = census.snapshot()
        await writer.release()
        withExtendedLifetime(readers) {}
        return alive
    }

    /// While the writer and two readers live, the census counts their three connections and the writer's cached
    /// statements; once they are gone it is back where it started, with no connection or statement closed twice.
    @Test func writerAndReadersCountTheirConnectionsAndStatementsUntilTheyGo() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let census = ResourceCensus.standalone()
        let before = census.snapshot()

        // Act
        let alive = try await Self.useStore(fixture, census: census)

        // Assert
        #expect(alive[Self.connections] == 3)
        #expect(alive[Self.statements] > 0)
        #expect(try census.snapshot().difference(from: before).isEmpty)
    }

    /// Each live subscription counts once and its deinit takes it out, so dropping every subscriber returns the feed's
    /// count to where it was.
    @Test func feedSubscriptionsCountUntilTheyAreReleased() throws {
        // Arrange
        let census = ResourceCensus.standalone()
        let feed = ChangeFeed(census: census)
        let before = census.snapshot()
        var subscriptions = [feed.subscribe([.timeline]), feed.subscribe([.summary]), feed.subscribeToEveryCommit()]
        let subscribed = census.snapshot()[.live(CensusName("feed.subscribers"))]

        // Act
        subscriptions.removeAll()

        // Assert
        #expect(subscribed == 3)
        #expect(subscriptions.isEmpty)
        #expect(try census.snapshot().difference(from: before).isEmpty)
    }

    /// Three committed rows move only their table, by exactly three (a commit's bookkeeping updates rows and adds none),
    /// and allowing that exact delta leaves nothing; an allowance of another delta still reports the table.
    @Test func rowCensusNamesTheTableThatGrewByItsExactDelta() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let writer = try await fixture.writer()
        let readers = try fixture.readers()
        let before = try await StoreRowCensus.rows(of: readers)

        // Act
        for index in 0..<3 {
            try await writer.insertProbe(label: "row \(index)")
        }
        let after = try await StoreRowCensus.rows(of: readers)

        // Assert
        let difference = after.difference(from: before)
        let grown = TableRowMove(table: "probe_item", before: 0, after: 3)
        #expect(difference.moves == [grown])
        #expect(difference.excluding(["probe_item": 3]).isEmpty)
        #expect(difference.excluding(["probe_item": 2]) == [grown])
    }

    /// A shared database counts its connections in the census it was opened with. With a checkpoint threshold of one
    /// frame, the commits of its creation queue background passes, so `close()` lets them run on the checkpointer's own
    /// connection and then closes that connection and the writer's while the database is still referenced, each once,
    /// with every statement finalised, and a later write fails (CR-W13-112).
    @Test func closingASharedDatabaseClosesItsWriterAndCheckpointConnectionsWhileItIsReferenced() async throws {
        // Arrange
        let census = ResourceCensus.standalone()
        let url = try TestScratch.newFolder(named: "shared").appending(path: "registry.sqlite", directoryHint: .notDirectory)
        let database = try await SharedDatabase.open(
            url, kind: .registry, modules: try SchemaModuleSet([NoteModule.self]), profile: .host, census: census,
            checkpoints: .passive(after: try CheckpointThreshold(frames: 1))
        ).database
        let opened = census.snapshot()[Self.connections]
        try await database.write { txn throws(StoreFailure) in try txn.execute(NoteInsert.body, "before the close") }

        // Act
        await database.close()
        let closed = census.snapshot()
        let later: Void? = try? await database.write { txn throws(StoreFailure) in try txn.execute(NoteInsert.body, "after the close") }

        // Assert
        #expect(opened > 0)
        #expect(closed[Self.connections] == 0)
        #expect(closed[Self.statements] == 0)
        #expect(closed[.liveImbalances(CensusName("sqlite.connections"))] == 0)
        #expect(later == nil)
    }
}
