import FabricCore
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Schema steps and data migrations survive being killed (C24, C84; DC 2.6, backbone 3.8).
///
/// Each kill is a real `SIGKILL` of a second OS process at a crash point inside a fenced transaction, so the
/// rollback is SQLite's own recovery of an interrupted write, not a simulated throw.
@Suite(.serialized, .scratchDirectory)
struct MigrationResumeTests {
    /// A newer build is killed inside its second schema step of three: the first step stays committed, the
    /// second leaves nothing behind, and the next owner runs exactly the two remaining steps; a third run finds
    /// nothing to do (C24).
    @Test(.enabled(if: SyncChildScenario.current == nil))
    func killMidMigrationResumes() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "sync")
        let older = try SchemaFixture(rootURL: root, modules: try MigrationScenarioModules.ledgerV1())
        let olderWriter = try await older.writer()
        for amount in [Int64(5), 7, 11] {
            try await SchemaFixture.write(olderWriter) { txn throws(StoreFailure) in
                try txn.execute(LedgerStatement.insert, amount, effect: .bookkeeping)
            }
        }
        await olderWriter.release()
        let child = try await SyncChild.run(.migrateLedger, root: root, crashRule: "migration.inStep(1)=terminate")
        let newer = try SchemaFixture(rootURL: root, modules: try MigrationScenarioModules.ledgerV4(), creation: .useExisting)
        let versionAfterKill = try await Self.ledgerVersion(newer)

        // Act
        let writer = try await newer.writer()
        let resumed = try await newer.migrator().runPendingSteps(
            writer: writer, context: SchemaFixture.context, trace: TraceID.random())
        let repeated = try await newer.migrator().runPendingSteps(
            writer: writer, context: SchemaFixture.context, trace: TraceID.random())
        await writer.release()
        let snapshot = try await newer.readers().read { txn throws(StoreFailure) in
            LedgerSnapshot(
                version: try txn.query(CatalogVersionQuery.version, LedgerV4Module.id.rawValue),
                total: try txn.query(LedgerTotalQuery.total, NoBindings()),
                indexes: try txn.query(LedgerIndexQuery.names, NoBindings()))
        }.value

        // Assert
        #expect(child.wasKilled, "\(child.output)")
        #expect(versionAfterKill == [2])
        #expect(
            resumed.applied.map(\.kind) == [
                .stepped(from: Versions.two, .schemaOnly), .stepped(from: Versions.three, .schemaOnly),
            ])
        #expect(resumed.applied.allSatisfy { $0.module == LedgerV4Module.id })
        #expect(repeated.outcome == .upToDate)
        #expect(snapshot == LedgerSnapshot(version: [4], total: [23], indexes: ["ledger_entry_amount"]))
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: SyncChild.finishedMarker).path(percentEncoded: false)))
    }

    /// The `eventDigest` data job over 12,000 events is killed inside ten different chunks, each in a fresh
    /// owner process; every kill leaves the job's progress exactly at the chunk it interrupted, and the result
    /// after the last owner finishes equals an uninterrupted run, row for row (C84). Weaker oracle: the
    /// expected rows come from Fabric's own uninterrupted run of the same job, which is the property under
    /// test.
    @Test(.enabled(if: SyncChildScenario.current == nil))
    func largestDataMigrationKilledAt10PointsEqualsUninterrupted() async throws {
        // Arrange
        let killPoints: [Int64] = [500, 1_500, 3_000, 4_500, 6_000, 7_000, 8_500, 9_500, 11_000, 11_500]
        let uninterrupted = try await Self.seededDigestStore()
        let interrupted = try await Self.seededDigestStore()

        // Act
        let expected = try await Self.migrateAndDrain(uninterrupted)
        try await Self.startDigestJob(interrupted)
        var kills: [DigestKill] = []
        for point in killPoints {
            let child = try await SyncChild.run(
                .drainDigest, root: interrupted.rootURL, crashRule: "migration.inDataChunk(\(point))=terminate")
            kills.append(DigestKill(killed: child.wasKilled, progress: try await Self.progress(interrupted)))
        }
        let resumed = try await Self.migrateAndDrain(interrupted)

        // Assert
        #expect(kills == killPoints.map { DigestKill(killed: true, progress: .running(processed: $0)) })
        #expect(expected.rows.count == 12_000)
        #expect(resumed.rows == expected.rows)
        #expect(expected.job == .complete)
        #expect(resumed.job == .complete)
    }

    /// The ledger module's version in the store's catalog.
    private static func ledgerVersion(_ fixture: SchemaFixture) async throws -> [Int64] {
        try await fixture.readers().read { txn throws(StoreFailure) in
            try txn.query(CatalogVersionQuery.version, LedgerV4Module.id.rawValue)
        }.value
    }

    /// A store of DC's modules and the digest module at version 1, with 12,000 events in 40 rooms.
    private static func seededDigestStore() async throws -> SchemaFixture {
        let fixture = try SchemaFixture(rootURL: try TestScratch.newFolder(named: "sync"), modules: try MigrationScenarioModules.digestV1())
        let writer = try await fixture.writer()
        try await EventSeeder.seed(writer, count: 12_000, rooms: 40)
        await writer.release()
        return try SchemaFixture(
            rootURL: fixture.rootURL, modules: try MigrationScenarioModules.digestV2(), creation: .useExisting)
    }

    /// Runs the digest module's step, which starts the data job, and releases the store.
    private static func startDigestJob(_ fixture: SchemaFixture) async throws {
        let writer = try await fixture.writer()
        _ = try await fixture.migrator(try MigrationScenarioModules.digestMigrations()).runPendingSteps(
            writer: writer, context: SchemaFixture.context, trace: TraceID.random())
        await writer.release()
    }

    /// Runs any pending step and drains the data job in this process, then reads the result.
    private static func migrateAndDrain(_ fixture: SchemaFixture) async throws -> DigestResult {
        let writer = try await fixture.writer()
        _ = try await fixture.migrator(try MigrationScenarioModules.digestMigrations()).runPendingSteps(
            writer: writer, context: SchemaFixture.context, trace: TraceID.random())
        _ = try await JobDrain(
            writer: writer, readers: try fixture.readers(), jobs: try MigrationScenarioModules.digestJobs(), role: .agent
        , time: .system).drainAvailable()
        await writer.release()
        return try await fixture.readers().read { txn throws(StoreFailure) in
            DigestResult(rows: try txn.query(DigestRowsQuery.all, NoBindings()), job: try txn.migrationJob(EventDigestBackfill.id))
        }.value
    }

    /// How far the digest job's row says it has come; the cursor is left out because the kill points name
    /// counts, not cursors.
    private static func progress(_ fixture: SchemaFixture) async throws -> DigestProgress {
        let lookup = try await fixture.readers().read { txn throws(StoreFailure) in
            try txn.migrationJob(EventDigestBackfill.id)
        }.value
        return switch lookup {
        case .running(let job): .running(processed: job.fraction.processed)
        case .complete: .complete
        }
    }
}

/// What the ledger store holds after the migration.
struct LedgerSnapshot: Sendable, Equatable {
    /// The catalog version rows.
    let version: [Int64]
    /// The total rows.
    let total: [Int64]
    /// The ledger's index names.
    let indexes: [String]
}

/// The digest job's outcome in one store.
struct DigestResult: Sendable {
    /// Every digest row.
    let rows: [DigestRow]
    /// The job's row.
    let job: MigrationJobLookup
}

/// What one killed owner left behind.
struct DigestKill: Sendable, Equatable {
    /// Whether the crash point killed the process.
    let killed: Bool
    /// The job's progress afterwards.
    let progress: DigestProgress
}

/// The digest job's progress as one killed owner left it.
enum DigestProgress: Sendable, Equatable {
    /// The job's row exists with this processed count.
    case running(processed: Int64)
    /// The job's row is gone: the job finished.
    case complete
}
