import FabricCore
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Data migration bookkeeping: job start, stale chunks, readiness reported to repositories (DC 2.6).
@Suite(.serialized, .scratchDirectory)
struct DataMigrationTests {
    /// The step that names the job starts it in its own transaction with the migration's estimate, and a
    /// repository of an area the job makes wait reports its progress while other areas report `complete`.
    @Test func runningJobMakesOnlyItsWaitingAreasReportProgress() async throws {
        // Arrange
        let fixture = try await Self.digestStore(events: 1_200)
        let writer = try await fixture.writer()
        let catalog = try MigrationScenarioModules.digestMigrations()
        _ = try await fixture.migrator(catalog).runPendingSteps(writer: writer, context: SchemaFixture.context, trace: TraceID.random())
        _ = try await SchemaFixture.write(writer) { txn throws(StoreFailure) in
            try txn.runMigrationChunk(EventDigestBackfill(), expecting: .start)
        }
        let readers = try fixture.readers()

        // Act
        let search = try await RepositoryReader(readers: readers, area: .search, migrations: catalog).read { _ in 0 }
        let roomList = try await RepositoryReader(readers: readers, area: .roomList, migrations: catalog).read { _ in 0 }

        // Assert
        #expect(search.migration == .inProgress(try MigrationFraction(processed: 500, total: 1_200)))
        #expect(roomList.migration == .complete)
    }

    /// A chunk planned from a cursor another owner has since moved writes nothing and reports `stale`; the
    /// stored progress is unchanged (backbone 6.3).
    @Test func chunkPlannedFromAMovedCursorIsStaleAndWritesNothing() async throws {
        // Arrange
        let fixture = try await Self.digestStore(events: 1_200)
        let writer = try await fixture.writer()
        _ = try await fixture.migrator(try MigrationScenarioModules.digestMigrations()).runPendingSteps(
            writer: writer, context: SchemaFixture.context, trace: TraceID.random())
        _ = try await SchemaFixture.write(writer) { txn throws(StoreFailure) in
            try txn.runMigrationChunk(EventDigestBackfill(), expecting: .start)
        }

        // Act
        let outcome = try await SchemaFixture.write(writer) { txn throws(StoreFailure) in
            try txn.runMigrationChunk(EventDigestBackfill(), expecting: .start)
        }
        let digests = try await fixture.readers().read { txn throws(StoreFailure) in
            try txn.query(DigestQuery.digestCount, NoBindings())
        }.value

        // Assert
        #expect(outcome == .stale)
        #expect(digests == [500])
    }

    /// A schema step that names a data job this build does not register fails as a store invariant and leaves
    /// the module at its old version.
    @Test func stepNamingAnUnregisteredJobFailsAndLeavesTheVersion() async throws {
        // Arrange
        let fixture = try await Self.digestStore(events: 10)
        let writer = try await fixture.writer()

        // Act
        let failure = await #expect(throws: StoreFailure.self) {
            _ = try await fixture.migrator(.empty).runPendingSteps(
                writer: writer, context: SchemaFixture.context, trace: TraceID.random())
        }
        let version = try await fixture.readers().read { txn throws(StoreFailure) in
            try txn.query(CatalogVersionQuery.version, DigestV2Module.id.rawValue)
        }.value

        // Assert
        #expect(
            failure
                == .constraint(
                    ConstraintName(kind: .storeInvariant, detail: "a schema step names data job eventDigest, which this build lacks")))
        #expect(version == [1])
    }

    /// Two migrations with one identifier are refused, and the deferred job of a migration is named after it,
    /// drains in either owner and runs first among jobs.
    @Test func catalogRefusesDuplicatesAndJobsAreUrgentAndAnyOwner() {
        // Arrange
        let migrations: [any DataMigration] = [EventDigestBackfill(), EventDigestBackfill()]

        // Act
        let refusal = #expect(throws: DataMigrationCatalogError.self) { try DataMigrationCatalog(migrations) }

        // Assert
        #expect(refusal == .duplicateJob(EventDigestBackfill.id))
        #expect(DataMigrationJob<EventDigestBackfill>.name == JobName("migration.eventDigest"))
        #expect(DataMigrationJob<EventDigestBackfill>.drainPolicy == .anyOwner)
        #expect(DataMigrationJob<EventDigestBackfill>.priority == .urgent)
    }

    /// Counts below zero are refused when a fraction is made, naming the count that was negative, while zero
    /// counts are a valid fraction that reads as done.
    @Test func negativeCountsAreRefusedAndZeroEstimateReadsAsDone() throws {
        // Arrange
        let processed: Int64 = -1
        let total: Int64 = -7

        // Act
        let negativeProcessed = #expect(throws: MigrationFractionError.self) {
            try MigrationFraction(processed: processed, total: 10)
        }
        let negativeTotal = #expect(throws: MigrationFractionError.self) {
            try MigrationFraction(processed: 0, total: total)
        }
        let empty = try MigrationFraction(processed: 0, total: 0)

        // Assert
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
