import FabricCore
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// Schema steps and data migrations survive the death of their owner (C24, C84; DC 2.6, backbone 3.8).
///
/// Each death is a crash world's in-process kill at a crash point inside a fenced transaction or right after its
/// commit: the world's files are cloned at that instant, the dying owner's later writes are dropped, and the next
/// owner opens the clone, as it would open the files a killed process left.
@Suite(.scratchDirectory)
struct MigrationResumeTests {
    /// The digest store and its uninterrupted migration, built once per test process and cloned by every case.
    static let seeded = ProcessOnce { try await DigestSeed.build() }

    /// A newer build runs the ledger module's three schema steps and dies inside step `k` (`migration.inStep(k)`) or
    /// right after its commit, for every step: the steps before stay committed, the dying one leaves nothing behind
    /// or is whole, and the next owner runs exactly the remaining steps; a third run finds nothing to do (C24). The
    /// totals and the index the steps make are the ones an uninterrupted migration makes.
    @Test(arguments: LedgerCrash.all)
    func killMidMigrationResumes(_ crash: LedgerCrash) async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "ledger")
        let older = try SchemaFixture(rootURL: root, modules: try MigrationScenarioModules.ledgerV1())
        let olderWriter = try await older.writer()
        for amount in [Int64(5), 7, 11] {
            try await SchemaFixture.write(olderWriter) { txn throws(StoreFailure) in
                try txn.execute(LedgerStatement.insert, amount, effect: .bookkeeping)
            }
        }
        await olderWriter.release()
        let world = try CrashWorld(root: root)

        // Act
        let killed = try await world.run(rules: [crash.rule]) { process async throws in
            let newer = try SchemaFixture(rootURL: process.incarnation.root, modules: try MigrationScenarioModules.ledgerV4(), creation: .useExisting)
            let writer = try await newer.writer(checkpoints: .manual)
            process.onEnd { await writer.release() }
            _ = try await newer.migrator().runPendingSteps(writer: writer, context: SchemaFixture.context, trace: TraceID.random())
        }
        let recovered = try await world.run { process async throws -> LedgerRecovery in
            let newer = try SchemaFixture(rootURL: process.incarnation.root, modules: try MigrationScenarioModules.ledgerV4(), creation: .useExisting)
            let versionAfterKill = try await Self.ledgerVersion(newer)
            let writer = try await newer.writer(checkpoints: .manual)
            process.onEnd { await writer.release() }
            let resumed = try await newer.migrator().runPendingSteps(writer: writer, context: SchemaFixture.context, trace: TraceID.random())
            let repeated = try await newer.migrator().runPendingSteps(writer: writer, context: SchemaFixture.context, trace: TraceID.random())
            let snapshot = try await newer.readers().read { txn throws(StoreFailure) in
                LedgerSnapshot(
                    version: try txn.query(CatalogVersionQuery.version, LedgerV4Module.id.rawValue),
                    total: try txn.query(LedgerTotalQuery.total, NoBindings()),
                    indexes: try txn.query(LedgerIndexQuery.names, NoBindings()))
            }.value
            return LedgerRecovery(
                versionAfterKill: versionAfterKill, resumed: resumed.applied.map(\.kind), resumedModules: Set(resumed.applied.map(\.module)),
                repeated: repeated.outcome, snapshot: snapshot)
        }

        // Assert
        let recovery = try recovered.outcome.get()
        #expect(killed.end.text == crash.boundary)
        #expect(recovered.end == .survived)
        #expect(recovery.versionAfterKill == [Int64(crash.stepsBeforeDeath) + 1])
        #expect(recovery.resumed == LedgerCrash.steps.dropFirst(crash.stepsBeforeDeath).map { .stepped(from: $0, .schemaOnly) })
        #expect(recovery.resumedModules.isSubset(of: [LedgerV4Module.id]))
        #expect(recovery.repeated == .upToDate)
        #expect(recovery.snapshot == LedgerSnapshot(version: [4], total: [23], indexes: ["ledger_entry_amount"]))
    }

    /// The `eventDigest` data job over 1,200 events, in chunks of 100, started by the digest module's schema step: a
    /// crash world over a clone of the store, seeded once per process, kills its owner inside the step or a chunk
    /// (`migration.inStep(0)`, `migration.inDataChunk(k)`) or right after the step's or the chunk's commit, for the step
    /// and every chunk. The next owner finds the step undone or whole, and the job's progress and digest rows exactly
    /// at the chunks committed before the death; after it finishes, the rows equal an uninterrupted run's, row for row,
    /// and the job is complete (C84). Weaker oracle: the expected rows come from Fabric's own uninterrupted run of the
    /// same job, which is the property under test.
    @Test(arguments: DigestCrash.all)
    func dataMigrationHaltedInAndAfterEveryChunkEqualsUninterrupted(_ crash: DigestCrash) async throws {
        // Arrange
        let seed = try await Self.seeded.value()
        let world = try CrashWorld(root: try seed.clone(into: TestScratch.newFolder(named: "world")))

        // Act
        let killed = try await world.run(rules: [crash.rule]) { process async throws in
            _ = try await DigestSeed.migrateAndDrain(root: process.incarnation.root)
        }
        let recovered = try await world.run { process async throws -> DigestRecovery in
            let left = try await DigestSeed.state(root: process.incarnation.root)
            return DigestRecovery(left: left, finished: try await DigestSeed.migrateAndDrain(root: process.incarnation.root))
        }

        // Assert
        let recovery = try recovered.outcome.get()
        #expect(seed.uninterrupted.rows.count == DigestSeed.eventCount)
        #expect(seed.uninterrupted.job == .complete)
        #expect(killed.end.text == crash.boundary)
        #expect(recovered.end == .survived)
        #expect(recovery.left == crash.left)
        #expect(recovery.finished.rows == seed.uninterrupted.rows)
        #expect(recovery.finished.job == .complete)
    }

    /// The ledger module's version in the store's catalog.
    private static func ledgerVersion(_ fixture: SchemaFixture) async throws -> [Int64] {
        try await fixture.readers().read { txn throws(StoreFailure) in
            try txn.query(CatalogVersionQuery.version, LedgerV4Module.id.rawValue)
        }.value
    }
}

/// Whether an owner dies before or after a transaction's commit.
enum MigrationDeath: Sendable, CustomStringConvertible {
    /// Inside the transaction, before `COMMIT`.
    case beforeCommit
    /// Right after `COMMIT`.
    case afterCommit

    /// The death as a case names it.
    var description: String {
        switch self {
        case .beforeCommit: "before its commit"
        case .afterCommit: "after its commit"
        }
    }
}

/// Where one ledger case kills the owner.
struct LedgerCrash: Sendable, CustomTestStringConvertible {
    /// The versions the ledger's three steps start from.
    static let steps = [SchemaVersion.first, Versions.two, Versions.three]

    /// Both deaths at every step.
    static let all = steps.indices.flatMap { [LedgerCrash(step: $0, death: .beforeCommit), LedgerCrash(step: $0, death: .afterCommit)] }

    /// The step's position in the run, counting from 0.
    let step: Int
    /// Before or after its commit.
    let death: MigrationDeath

    /// The scope rule that kills there: the step's own point, or its commit, the run's `step + 1`-th.
    var rule: CrashScopeRule {
        switch death {
        case .beforeCommit: CrashScopeRule(name: "migration.inStep", match: .index(step), action: .halt)
        case .afterCommit: CrashScopeRule(name: "store.afterCommit", match: .occurrence(step + 1), action: .halt)
        }
    }

    /// The boundary the owner dies at, as a crash world names it.
    var boundary: String {
        switch death {
        case .beforeCommit: "migration.inStep(\(step))#\(step + 1)"
        case .afterCommit: "store.afterCommit#\(step + 1)"
        }
    }

    /// The steps in the store when the owner died.
    var stepsBeforeDeath: Int {
        switch death {
        case .beforeCommit: step
        case .afterCommit: step + 1
        }
    }

    /// The case as the test run names it.
    var testDescription: String {
        "step \(step) \(death)"
    }
}

/// What the next owner of the ledger store found and did.
struct LedgerRecovery: Sendable {
    /// The ledger's version in the catalog when it opened the store.
    let versionAfterKill: [Int64]
    /// The steps its run applied.
    let resumed: [AppliedSchemaWorkKind]
    /// The modules they belong to.
    let resumedModules: Set<SchemaModuleID>
    /// What a second run found.
    let repeated: MigrationOutcome
    /// The store afterwards.
    let snapshot: LedgerSnapshot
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

/// Where one digest case kills the owner: in or after the step, or in or after a chunk of the job.
struct DigestCrash: Sendable, CustomTestStringConvertible {
    /// The job's chunks: twelve of 100 events, then the one that finds no more and finishes.
    static let chunks = 13

    /// Both deaths at the step and at every chunk.
    static let all = [DigestCrash(unit: .step, death: .beforeCommit), DigestCrash(unit: .step, death: .afterCommit)]
        + (0..<chunks).flatMap { [DigestCrash(unit: .chunk($0), death: .beforeCommit), DigestCrash(unit: .chunk($0), death: .afterCommit)] }

    /// The transaction the owner dies in or after.
    let unit: DigestUnit
    /// Before or after its commit.
    let death: MigrationDeath

    /// The owner's commits up to and including the unit's: the step's is the first, chunk `k`'s the `k + 2`-th.
    private var commit: Int {
        switch unit {
        case .step: 1
        case .chunk(let index): index + 2
        }
    }

    /// The scope rule that kills there: the unit's own point, or its commit.
    var rule: CrashScopeRule {
        switch (unit, death) {
        case (.step, .beforeCommit): CrashScopeRule(name: "migration.inStep", match: .index(0), action: .halt)
        case (.chunk(let index), .beforeCommit):
            CrashScopeRule(name: "migration.inDataChunk", match: .index(index * DigestSeed.chunkSize), action: .halt)
        case (_, .afterCommit): CrashScopeRule(name: "store.afterCommit", match: .occurrence(commit), action: .halt)
        }
    }

    /// The boundary the owner dies at, as a crash world names it.
    var boundary: String {
        switch (unit, death) {
        case (.step, .beforeCommit): "migration.inStep(0)#1"
        case (.chunk(let index), .beforeCommit): "migration.inDataChunk(\(index * DigestSeed.chunkSize))#\(index + 1)"
        case (_, .afterCommit): "store.afterCommit#\(commit)"
        }
    }

    /// What the next owner finds: the digest module's version, the job's progress and the digest rows.
    var left: DigestState {
        switch (unit, death) {
        case (.step, .beforeCommit): DigestState(version: [1], progress: .complete, digests: 0)
        case (.step, .afterCommit): DigestState(version: [2], progress: .running(processed: 0), digests: 0)
        case (.chunk(let index), .beforeCommit):
            DigestState(version: [2], progress: .running(processed: Int64(index * DigestSeed.chunkSize)), digests: Int64(index * DigestSeed.chunkSize))
        case (.chunk(let index), .afterCommit):
            index + 1 == Self.chunks
                ? DigestState(version: [2], progress: .complete, digests: Int64(DigestSeed.eventCount))
                : DigestState(
                    version: [2], progress: .running(processed: Int64((index + 1) * DigestSeed.chunkSize)),
                    digests: Int64((index + 1) * DigestSeed.chunkSize))
        }
    }

    /// The case as the test run names it.
    var testDescription: String {
        switch unit {
        case .step: "step \(death)"
        case .chunk(let index): "chunk \(index) \(death)"
        }
    }
}

/// A transaction of the digest migration.
enum DigestUnit: Sendable {
    /// The schema step that starts the job.
    case step
    /// The job's chunk, counting from 0.
    case chunk(Int)
}

/// The digest store of the data migration cases and its uninterrupted migration.
struct DigestSeed: Sendable {
    /// Events in the store.
    static let eventCount = 1_200
    /// Events per chunk of the job.
    static let chunkSize = 100

    /// The closed seeded store's folder, in the process's scratch folder; never opened after seeding.
    let folder: URL
    /// What an uninterrupted migration of a clone leaves.
    let uninterrupted: DigestResult

    /// A copy-on-write clone of the seeded store in `folder`, which the world then owns.
    func clone(into folder: URL) throws -> URL {
        let root = folder.appending(path: "store", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: self.folder, to: root)
        return root
    }

    /// Seeds DC's modules and the digest module at version 1 with 1,200 events in 40 rooms in a folder of the
    /// process's scratch folder, then migrates a clone without interruption.
    static func build() async throws -> DigestSeed {
        let folder = try TestScratch.processFolder().appending(path: "digest-crash-\(UUID().uuidString)", directoryHint: .isDirectory)
        let seed = folder.appending(path: "seed", directoryHint: .isDirectory)
        let reference = folder.appending(path: "reference", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: seed, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: reference, withIntermediateDirectories: false)
        let fixture = try SchemaFixture(rootURL: seed, modules: try MigrationScenarioModules.digestV1(), creation: .useExisting)
        _ = try await StoreTemplates.createAccountStore(fixture.store, modules: fixture.modules, creator: .app)
        let writer = try await fixture.writer()
        try await EventSeeder.seed(writer, count: eventCount, rooms: 40)
        await writer.release()
        let unmigrated = DigestSeed(folder: seed, uninterrupted: DigestResult(rows: [], job: .complete))
        let uninterrupted = try await migrateAndDrain(root: try unmigrated.clone(into: reference))
        return DigestSeed(folder: seed, uninterrupted: uninterrupted)
    }

    /// Opens the store in `root` as the newer build, runs any pending step and drains the data job on a manual clock
    /// nobody advances (a chunk that fails backs the job off for the rest of the drain), then reads the result.
    static func migrateAndDrain(root: URL) async throws -> DigestResult {
        let fixture = try SchemaFixture(rootURL: root, modules: try MigrationScenarioModules.digestV2(), creation: .useExisting)
        let writer = try await fixture.writer(checkpoints: .manual)
        let migrations = try MigrationScenarioModules.digestMigrations(chunkSize: Int64(chunkSize))
        do {
            _ = try await fixture.migrator(migrations).runPendingSteps(writer: writer, context: SchemaFixture.context, trace: TraceID.random())
            _ = try await JobDrain(
                writer: writer, readers: try fixture.readers(), jobs: try MigrationScenarioModules.digestJobs(chunkSize: Int64(chunkSize)),
                role: .app, time: ManualTimeSource().timeSource, jitter: .none
            ).drainAvailable()
        } catch {
            await writer.release()
            throw error
        }
        await writer.release()
        return try await fixture.readers().read { txn throws(StoreFailure) in
            DigestResult(rows: try txn.query(DigestRowsQuery.all, NoBindings()), job: try txn.migrationJob(EventDigestBackfill.id))
        }.value
    }

    /// The digest module's version, the job's progress and the digest rows of the closed store in `root` (no rows
    /// before version 2, which adds their table).
    static func state(root: URL) async throws -> DigestState {
        let fixture = try SchemaFixture(rootURL: root, modules: try MigrationScenarioModules.digestV2(), creation: .useExisting)
        return try await fixture.readers().read { txn throws(StoreFailure) in
            let progress: DigestProgress =
                switch try txn.migrationJob(EventDigestBackfill.id) {
                case .running(let job): .running(processed: job.fraction.processed)
                case .complete: .complete
                }
            let version = try txn.query(CatalogVersionQuery.version, DigestV2Module.id.rawValue)
            let digests = version == [2] ? try txn.query(DigestQuery.digestCount, NoBindings()).first ?? 0 : 0
            return DigestState(version: version, progress: progress, digests: digests)
        }.value
    }
}

/// The digest job's outcome in one store.
struct DigestResult: Sendable {
    /// Every digest row.
    let rows: [DigestRow]
    /// The job's row.
    let job: MigrationJobLookup
}

/// What a dead owner left of the digest migration.
struct DigestState: Sendable, Equatable {
    /// The digest module's catalog version rows.
    let version: [Int64]
    /// The job's progress.
    let progress: DigestProgress
    /// The digest rows written.
    let digests: Int64
}

/// What the next owner of the digest store found and made of it.
struct DigestRecovery: Sendable {
    /// The store as the dead owner left it.
    let left: DigestState
    /// The store after the next owner finished the migration.
    let finished: DigestResult
}

/// The digest job's progress.
enum DigestProgress: Sendable, Equatable {
    /// The job's row exists with this processed count.
    case running(processed: Int64)
    /// The job's row is gone: the job finished, or never started.
    case complete
}

extension CrashRunEnd {
    /// The boundary a killed incarnation died at (`name#k`), or `survived`.
    var text: String {
        switch self {
        case .survived: "survived"
        case .killed(let boundary): boundary.text
        }
    }
}
