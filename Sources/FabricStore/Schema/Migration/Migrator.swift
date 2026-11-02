package import FabricCore
internal import FabricSQLite
internal import os

/// Brings an owned account store to this build's module versions (DC 2.6, 2.7 step 3; backbone 3.8).
///
/// Runs only through a `FencedWriter`, so only the holder of a consumed lease migrates. Each unit of schema
/// work (creating a module the store lacks, or one step of a module) is one fenced transaction that re-reads
/// the catalog before it acts, so a kill between units resumes at the next one and a repeated run changes
/// nothing (`killMidMigrationResumes`). A step that names a data job starts that job's `migration_job` row in
/// the same transaction, so the job can never be lost between the step and its first chunk.
///
/// Every unit reaches the crash point `migration.inStep(k)` after its statements and before its commit, where
/// `k` is the unit's position among this run's pending units, and is measured against the 100 ms budget of
/// backbone 3.8 inside a `store.migrationStep` interval.
///
/// ```swift
/// let migrator = Migrator(modules: try AccountSchema.dataCoreModuleSet(), dataMigrations: catalog, profile: .app)
/// let report = try await migrator.runPendingSteps(writer: writer, context: context, trace: trace)
/// ```
package struct Migrator: Sendable {
    /// The account-store modules this build knows, `core` included.
    private let modules: SchemaModuleSet
    /// The data migrations steps may start.
    private let dataMigrations: DataMigrationCatalog
    /// The connection sizes of this process, for the catalog read.
    private let profile: ConnectionProfile
    /// This build, compared with the catalog's floors.
    private let build: BuildNumber

    /// A migrator for a build with the given modules and data migrations.
    package init(
        modules: SchemaModuleSet, dataMigrations: DataMigrationCatalog, profile: ConnectionProfile,
        build: BuildNumber = BuildIdentity.buildNumber
    ) {
        self.modules = modules
        self.dataMigrations = dataMigrations
        self.profile = profile
        self.build = build
    }

    /// Runs every pending unit of schema work, one fenced transaction each.
    ///
    /// Throws `schemaTooNew` before writing anything when the store holds a module newer than this build or
    /// a floor above it; the store then stays read-only for this build (backbone 3.8).
    package func runPendingSteps(writer: FencedWriter, context: CommitContext, trace: TraceID)
        async throws(StoreFailure) -> MigrationReport
    {
        let pending = try pendingWork(of: writer.store)
        var applied: [AppliedSchemaWork] = []
        for (position, work) in pending.enumerated() {
            if let unit = try await apply(work, at: position, writer: writer, context: context, trace: trace) {
                applied.append(unit)
            }
        }
        return MigrationReport(applied: applied)
    }

    /// The units this build must run, read on a connection that cannot write the store.
    private func pendingWork(of store: StoreLocation) throws(StoreFailure) -> [PendingSchemaWork] {
        let connection = try ConnectionOpener(kind: .accountStore, profile: profile)
            .open(store.paths.store, as: .inspection, mode: .existingOnly)
        defer { connection.close() }
        let verdict = SchemaVerdict(
            records: try SchemaCatalog.records(on: connection), modules: modules, build: build,
            evolution: .ownerMigrated)
        switch verdict.access {
        case .writable: return verdict.pending
        case .readOnly(let version), .unreadable(let version): throw .schemaTooNew(version)
        }
    }

    /// Applies one unit in its own fenced transaction; `nil` when an earlier run had already applied it.
    private func apply(
        _ work: PendingSchemaWork, at position: Int, writer: FencedWriter, context: CommitContext, trace: TraceID
    ) async throws(StoreFailure) -> AppliedSchemaWork? {
        let dataMigrations = dataMigrations
        let interval = Signposts.begin(.storeMigrationStep)
        defer { interval.end() }
        let stopwatch = Stopwatch.start()
        let result = try await writer.write(.job(.schemaMigration, trace), context: context) { txn throws(StoreFailure) in
            let outcome = try txn.applySchemaWork(work)
            if case .applied = outcome, case .dataJob(let job) = work.followUp {
                try txn.startDataJob(job, from: dataMigrations)
            }
            try CrashSite.reach(CrashPoint("migration.inStep", index: position))
            return SchemaWorkResult(outcome: outcome, statementSteps: txn.statementSteps)
        }.value
        let duration = stopwatch.elapsed()
        guard case .applied = result.outcome else {
            return nil
        }
        Log.migration.notice(
            "schema work applied to module \(work.module.id.rawValue, privacy: .public) in \(duration.description, privacy: .public)"
        )
        return AppliedSchemaWork(
            module: work.module.id, kind: work.appliedKind, duration: duration, statementSteps: result.statementSteps)
    }
}

/// What a migration run did (DC 2.7 step 3).
package struct MigrationReport: Sendable {
    /// The units applied by this run, in order.
    package let applied: [AppliedSchemaWork]

    /// The data jobs this run started, for the runtime to schedule after the first frame.
    package var startedDataJobs: [DataMigrationJobID] {
        applied.compactMap { unit in
            guard case .stepped(_, .dataJob(let job)) = unit.kind else {
                return nil
            }
            return job
        }
    }

    /// Whether the run found every module current.
    package var outcome: MigrationOutcome {
        applied.isEmpty ? .upToDate : .migrated(steps: applied.count, followUps: startedDataJobs)
    }
}

/// One unit of schema work a run applied.
package struct AppliedSchemaWork: Sendable {
    /// The module concerned.
    package let module: SchemaModuleID
    /// What was done to it.
    package let kind: AppliedSchemaWorkKind
    /// The transaction's real time, for logs and the migration bench (backbone 3.8's 100 ms on a 100,000-event
    /// store): a `Stopwatch` reading, never an input to a decision and never compared by a gating test.
    package let duration: DiagnosticDuration
    /// The SQLite steps the unit's transaction ran before its commit: the counted work of the unit, which tests
    /// compare across store sizes in place of the 100 ms (docs/TESTING.md rule 4). Never an input to a decision.
    package let statementSteps: Int64
}

/// What one unit's transaction returned: whether it applied, and the steps it ran.
private struct SchemaWorkResult: Sendable {
    /// Applied, or already applied by an earlier run.
    let outcome: SchemaWorkOutcome
    /// `WriteTransaction.statementSteps` before the commit.
    let statementSteps: Int64
}

/// What a unit of schema work did to its module.
package enum AppliedSchemaWorkKind: Sendable, Equatable {
    /// The module was created at its current version.
    case created(SchemaVersion)
    /// One step ran from the version, with what follows it.
    case stepped(from: SchemaVersion, MigrationFollowUp)
}

extension PendingSchemaWork {
    /// The data job a step starts, if any.
    fileprivate var followUp: MigrationFollowUp {
        switch self {
        case .create: .schemaOnly
        case .step(_, let step): step.followUp
        }
    }

    /// The report form of the unit.
    fileprivate var appliedKind: AppliedSchemaWorkKind {
        switch self {
        case .create(let module): .created(module.currentVersion)
        case .step(_, let step): .stepped(from: step.from, step.followUp)
        }
    }
}

extension WriteTransaction {
    /// Starts the data job a step names, with the estimate its migration reads in this transaction.
    fileprivate mutating func startDataJob(_ job: DataMigrationJobID, from catalog: DataMigrationCatalog)
        throws(StoreFailure)
    {
        switch catalog.migration(job) {
        case .registered(let migration):
            try startMigrationJob(job, total: try migration.estimateTotal(in: self))
        case .unregistered:
            throw .constraint(
                ConstraintName(kind: .storeInvariant, detail: "a schema step names data job \(job.rawValue), which this build lacks"))
        }
    }
}
