import FabricCore
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Data migrations start with the schema change and resume from committed chunks.
@Suite(.serialized, .scratchDirectory)
struct DataMigrationTests {
    @Test func committedChunkReportsItsProgress() async throws {
        let fixture = try await Self.digestStore(events: 1_200)
        let writer = try await fixture.writer()
        _ = try await writer.runPendingMigrations(fixture.modules, trace: .random(), context: SchemaFixture.context)
        _ = try await SchemaFixture.write(writer) { txn throws(StoreFailure) in
            try txn.runMigrationChunk(EventDigestBackfill(), expecting: .start)
        }
        let readers = try fixture.readers()
        let progress = try await readers.read { snapshot throws(StoreFailure) in try snapshot.runningMigrationJobs() }.value
        #expect(progress.first?.fraction == (try MigrationFraction(processed: 500, total: 1_200)))
        await writer.release()
    }

    /// A chunk planned from a cursor another owner has since moved writes nothing and reports `stale`; the
    /// stored progress is unchanged (backbone 6.3).
    @Test func chunkPlannedFromAMovedCursorIsStaleAndWritesNothing() async throws {
        let fixture = try await Self.digestStore(events: 1_200)
        let writer = try await fixture.writer()
        _ = try await writer.runPendingMigrations(fixture.modules, trace: .random(), context: SchemaFixture.context)
        _ = try await SchemaFixture.write(writer) { txn throws(StoreFailure) in
            try txn.runMigrationChunk(EventDigestBackfill(), expecting: .start)
        }

        let outcome = try await SchemaFixture.write(writer) { txn throws(StoreFailure) in
            try txn.runMigrationChunk(EventDigestBackfill(), expecting: .start)
        }
        let digests = try await fixture.readers().read { txn throws(StoreFailure) in
            try txn.query(DigestQuery.digestCount, NoBindings())
        }.value

        #expect(outcome == .stale)
        #expect(digests == [500])
    }

    @Test func digestIsRegisteredFromItsSchemaInEitherOwner() throws {
        let modules = try MigrationScenarioModules.digestV2()
        #expect(modules.backfills.map { type(of: $0).id } == [EventDigestBackfill.id])
        #expect(DataMigrationJob<EventDigestBackfill>.name == JobName("migration.eventDigest"))
        #expect(DataMigrationJob<EventDigestBackfill>.drainPolicy == .anyOwner)
        #expect(DataMigrationJob<EventDigestBackfill>.priority == .urgent)
    }

    /// Counts below zero are refused when a fraction is made, naming the count that was negative, while zero
    /// counts are a valid fraction that reads as done.
    @Test func negativeCountsAreRefusedAndZeroEstimateReadsAsDone() throws {
        let processed: Int64 = -1
        let total: Int64 = -7

        let negativeProcessed = #expect(throws: MigrationFractionError.self) {
            try MigrationFraction(processed: processed, total: 10)
        }
        let negativeTotal = #expect(throws: MigrationFractionError.self) {
            try MigrationFraction(processed: 0, total: total)
        }
        let empty = try MigrationFraction(processed: 0, total: 0)

        #expect(negativeProcessed == .negativeProcessed(-1))
        #expect(negativeTotal == .negativeTotal(-7))
        #expect(empty.processed == 0)
        #expect(empty.total == 0)
        #expect(empty.fraction == 1)
    }

    /// A store of DC's modules with the digest module at version 2 pending, holding `events` events.
    private static func digestStore(events: Int) async throws -> SchemaFixture {
        let older = try SchemaFixture(rootURL: try TestScratch.newFolder(named: "sync"), modules: try MigrationScenarioModules.digestV1())
        let writer = try await older.writer()
        try await EventSeeder.seed(writer, count: events, rooms: 3)
        await writer.release()
        return try SchemaFixture(rootURL: older.rootURL, modules: try MigrationScenarioModules.digestV2(), creation: .useExisting)
    }
}
