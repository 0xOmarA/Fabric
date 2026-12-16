package import FabricCore
package import FabricSQLite
internal import os

/// The fenced single writer of one account store in one process (backbone 2.3, 3.2).
///
/// Constructible only by consuming an `OwnershipLease`, so owning the writer is proof of ownership (backbone
/// 3.4). Every `write` is `BEGIN IMMEDIATE`, the fence check against `ownership.generation`, the body, the
/// projections by stage, `commit_seq + 1`, `COMMIT`, then publication to the change feed. A generation other
/// than the lease's rolls the transaction back, throws `fenced` and revokes the writer for good: every later
/// `write` throws `fenced` without touching the database, even if the kernel lock was bypassed (F2).
///
/// ```swift
/// let committed = try await writer.write(.commandImport(trace), context: context) { txn in
///     try txn.execute(NoteStatement.insert, Parameters(Int64(1), "hi"), effect: .changes([.outgoing: [.account]]))
/// }
/// ```
package actor FencedWriter {
    /// The store this writer covers.
    package nonisolated let store: StoreLocation
    /// The generation of the lease this writer consumed.
    package nonisolated let generation: OwnershipGeneration
    /// The writer's queue (see `StoreExecutors.swift`).
    nonisolated let queue: StoreQueue
    /// Live commits ahead of background history (`WriteUrgency`).
    package nonisolated let urgency = WriteUrgency()
    /// The writer connection.
    private let connection: SQLiteConnection
    /// The lease's lock as a grant to write the store: the checkpoint connections open under it, so none opens once the
    /// lease is released.
    package nonisolated let grant: WriteGrant
    /// Checkpoints the writer's log between its transactions, never inside a commit (DC 2.1).
    package nonisolated let checkpointer: BackgroundCheckpointer
    /// The lease, held until the writer is released or deinitialised.
    private let lease: OwnershipLease
    /// The store's projections.
    private let registry: ProjectionRegistry
    /// The sealing key source.
    private let sealing: any SealingKeyProvider
    /// The in-process change feed.
    private let feed: ChangeFeed
    /// Whether the writer may still write.
    private var state: WriterState = .active
    /// The flush the connection's `synchronous` level gives a commit now: `durable` (the file's own level) between
    /// transactions, `deferred` only around a deferred commit, or after one whose restore failed until the next
    /// durable write sets the file's level again before it begins.
    private var connectionFlush = CommitFlush.durable
    /// Whether the writer's connection makes its file's syncs (`StoreSyncs`): declared everywhere but in the test host.
    private let syncs: StoreSyncs

    /// Created only by consuming a lease (backbone 3.2), with the connection sizes of the lease's role (DC 2.1);
    /// `checkpoints` decides when the background checkpointer runs (tests pass `.manual` to show that commits never
    /// checkpoint). The writer's and the checkpointer's connections count in `census` (backbone 6.4).
    package init(
        store: StoreLocation, lease: consuming OwnershipLease, registry: ProjectionRegistry,
        sealing: any SealingKeyProvider, feed: ChangeFeed, checkpoints: CheckpointPolicy = .standard,
        census: ResourceCensus = .standalone()
    ) throws(StoreFailure) {
        /// The sizes of the lease's role, read before the lease is handed on.
        let profile = ConnectionProfile(lease.role)
        try self.init(
            store: store, lease: lease, profile: profile, registry: registry, sealing: sealing, feed: feed, checkpoints: checkpoints,
            census: census)
    }

    /// Created only by consuming a lease (backbone 3.2), with the connection sizes `profile` (DC 2.1, change record
    /// CR-W6-5): the test host's lease names the role `host` whichever role it behaves as, and a host behaving as the
    /// agent writes with the agent's sizes, so the agent's footprint budget measured on it (BB-A22) is measured with
    /// the agent's page cache. The writer's and the checkpointer's connections count in `census` (backbone 6.4).
    package init(
        store: StoreLocation, lease: consuming OwnershipLease, profile: ConnectionProfile, registry: ProjectionRegistry,
        sealing: any SealingKeyProvider, feed: ChangeFeed, checkpoints: CheckpointPolicy = .standard,
        census: ResourceCensus = .standalone()
    ) throws(StoreFailure) {
        guard lease.store == store else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the lease covers another store"))
        }
        self.store = store
        generation = lease.generation
        self.grant = WriteGrant.owner(store.paths, lease.lock)
        syncs = profile.syncs
        connection = try ConnectionOpener(kind: .accountStore, profile: profile, census: census)
            .open(store.paths.store, as: .writer(self.grant))
        checkpointer = try BackgroundCheckpointer.attached(
            to: connection, file: store.paths.store, kind: .accountStore, grant: self.grant, profile: profile, policy: checkpoints,
            census: census)
        self.lease = lease
        self.registry = registry
        self.sealing = sealing
        self.feed = feed
        queue = StoreQueue(label: "app.fabric.store.writer")
    }

    /// A connection of the account store under this writer's grant with the search file `search` attached for
    /// writing (a missing file is created through the attachment, DC 2.8.1): the search side's connection, which
    /// writes only the attached file. Opened beside this writer's own connection, never in its transactions.
    package nonisolated func searchConnection(
        _ search: SearchFileAttachment, profile: ConnectionProfile, census: ResourceCensus
    ) throws(StoreFailure) -> SQLiteConnection {
        try ConnectionOpener(kind: .accountStore, profile: profile, census: census, searchFile: search, searchCreation: .createIfMissing)
            .open(store.paths.store, as: .writer(grant))
    }

    /// The search side's writing connection (`SearchFileConnection`): `searchConnection`'s connection with its
    /// transactions and the checkpointer that follows the search file's log.
    package nonisolated func searchFileConnection(
        _ search: SearchFileAttachment, profile: ConnectionProfile, census: ResourceCensus,
        onSearchCheckpoint: (@Sendable (Int64) -> Void)? = nil
    ) throws(StoreFailure) -> SearchFileConnection {
        try SearchFileConnection(
            try searchConnection(search, profile: profile, census: census), store: store.paths.store, attachment: search, grant: grant,
            profile: profile, census: census, onSearchCheckpoint: onSearchCheckpoint)
    }

    /// BEGIN IMMEDIATE, fence check, body, projections by stage, commit_seq + 1, COMMIT, publish.
    /// Any thrown failure rolls the whole transaction back.
    ///
    /// `flush` is how the commit reaches the disk: as the account store's durability promises (`durable`, a full sync
    /// of the log), or without a sync of its own (`deferred`, for a commit whose loss its owner recovers: the
    /// reconciler's record, PN 1.8.4). The level is set before `BEGIN` (SQLite refuses to change it inside a
    /// transaction, F4) and the file's own level is back before `write` returns.
    ///
    /// The generic crash points `store.beforeCommit` and `store.afterCommit` (DC 20.3) sit just before `COMMIT`
    /// and right after it, before the feed publishes; a `fail` or `halt` at `afterCommit` leaves the commit in
    /// the file and throws without publishing it, as a kill at that instant would.
    ///
    /// `.otherProcess` describes a commit some other process made and is refused with a `storeInvariant`
    /// constraint before any statement runs, so a local write can never claim it.
    package func write<Value: Sendable>(
        _ origin: CommitOrigin, context: CommitContext, flush: CommitFlush = .durable,
        _ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value
    ) throws(StoreFailure) -> Committed<Value> {
        if case .revoked(let found) = state {
            throw .fenced(expected: generation, found: found)
        }
        if case .otherProcess = origin {
            throw .constraint(
                ConstraintName(kind: .storeInvariant, detail: "a write cannot have the origin of another process"))
        }
        try setFlush(flush)
        defer {
            if flush != .durable {
                restoreFlush()
            }
        }
        let interval = Signposts.begin(.storeTransaction)
        defer { interval.end() }
        do {
            try StatementRunner.script("BEGIN IMMEDIATE", on: connection)
        } catch .busy {
            Log.store.fault("BEGIN IMMEDIATE was busy on a fenced writer: another writer holds the store")
            throw .busy
        }
        do {
            try checkFence()
            var transaction = WriteTransaction(
                generation: generation, origin: origin, context: context, connection: connection, registry: registry,
                sealing: sealing)
            let value = try body(&transaction)
            try transaction.runProjections(Set(ProjectionStage.allCases), restrictedTo: .everything)
            let commitSeq = try advanceCommitSeq()
            try CrashSite.reach(CommitBoundary.store(.beforeCommit, file: store.paths.store))
            try StatementRunner.script("COMMIT", on: connection)
            try CrashSite.reach(CommitBoundary.store(.afterCommit, file: store.paths.store))
            let record = CommitRecord(
                commitSeq: commitSeq, generation: generation, origin: origin, changes: transaction.dirty.published)
            feed.publish(record)
            return Committed(value: value, record: record)
        } catch {
            rollBack()
            if case .diskFull = error {
                Signposts.emit(.storeDiskFull)
            }
            throw error
        }
    }

    /// Runs every pending schema step of `modules`, one fenced transaction per step (backbone 3.8, DC 2.6).
    ///
    /// A module the store lacks is created; a module behind this build is stepped forward from its stored
    /// version. Each step re-reads the catalog inside its transaction, so a kill between steps resumes at the
    /// next one and a repeated run changes nothing.
    package func runPendingMigrations(
        _ modules: SchemaModuleSet, trace: TraceID, context: CommitContext, build: BuildNumber = BuildIdentity.buildNumber
    ) throws(StoreFailure) -> [AppliedSchemaWork] {
        let verdict = SchemaVerdict(
            records: try SchemaCatalog.records(on: connection), modules: modules, build: build,
            evolution: .ownerMigrated)
        switch verdict.access {
        case .writable: break
        case .readOnly(let version), .unreadable(let version): throw .schemaTooNew(version)
        }
        var applied: [AppliedSchemaWork] = []
        for (position, work) in verdict.pending.enumerated() {
            let interval = Signposts.begin(.storeMigrationStep)
            defer { interval.end() }
            let result = try write(.job(.schemaMigration, trace), context: context) { txn throws(StoreFailure) -> AppliedSchemaWork? in
                guard try SchemaCatalog.apply(work, on: txn.connection) == .applied else { return nil }
                let kind: AppliedSchemaWorkKind
                switch work {
                case .create(let module):
                    kind = .created(module.currentVersion)
                case .step(_, let step):
                    kind = .stepped(from: step.from)
                    if let job = step.backfill {
                        try txn.startMigrationJob(type(of: job).id, total: try job.estimateTotal(in: txn))
                    }
                }
                try CrashSite.reach(CrashPoint("migration.inStep", index: position))
                return AppliedSchemaWork(module: work.module.id, kind: kind, statementSteps: txn.statementSteps)
            }
            if let unit = result.value {
                applied.append(unit)
                Log.migration.notice("schema step applied to module \(unit.module.rawValue, privacy: .public)")
            }
        }
        return applied
    }

    /// The durability pragmas of the writer connection (store probe, weaker oracle).
    package func durabilityReport() throws(StoreFailure) -> DurabilityReport {
        try DurabilityReport.read(connection)
    }

    /// Stops the background checkpointer, closes the connection and releases the lock; every later `write`
    /// throws `fenced`. The checkpointer stops first, so no pass it has queued opens its checkpoint connection
    /// after the writer closed and before the lock is released.
    ///
    /// What `lsof` shows afterwards: while read-only connections of this process stay open on the store (an
    /// agent's reader pools, which agent access keeps for an approved client), the store file is still listed open
    /// read-write (`u`) by this process. That is the descriptor of the writer connection closed here, which SQLite's
    /// unix layer keeps rather than closes, since closing any descriptor of a file drops every lock the process holds
    /// on it, the readers' among them; SQLite closes it when the process's last connection on the file closes, and
    /// a later read-write open may reuse it, which only a new holder of `owner.lock` can make. No connection uses it,
    /// nothing writes through it (`ReleasedWriterTests`), and the log file (`-wal`) shows no read-write descriptor once
    /// the writer closed, which tells a parked descriptor from a writer connection. Ownership is `owner.lock` and the
    /// generation, never which process has the store file open read-write.
    package func release() {
        guard case .active = state else {
            return
        }
        state = .revoked(found: generation)
        checkpointer.stop()
        connection.close()
        lease.lock.release()
        Log.ownership.notice("released store ownership: generation \(self.generation.value, privacy: .public)")
    }

    /// Closes the writer like `release()` but keeps `owner.lock` held and hands it to the caller (change record of
    /// W9.1, backbone 10.5): the logout journal's wipe takes the lease of an account this process still owns from
    /// its own ownership coordinator (`acquireForWipe`, EI 1.11, PN 1.3.2), and a second open of the lock file in
    /// the same process would conflict with this descriptor (F1), so the held lock moves instead. Every later
    /// `write` throws `fenced`; a writer already released or fenced holds no lock and answers `alreadyReleased`.
    package func releaseRetainingLock() -> LockRetention {
        guard case .active = state else {
            return .alreadyReleased
        }
        state = .revoked(found: generation)
        checkpointer.stop()
        connection.close()
        guard let moved = lease.lock.transferred() else {
            return .alreadyReleased
        }
        Log.ownership.notice("closed the writer and kept the lock: generation \(self.generation.value, privacy: .public)")
        return .retained(RetainedOwnerLock(store: store, generation: generation, lock: moved))
    }

    /// Gives the connection the `synchronous` level of `flush`, outside any transaction; a failure throws before the
    /// transaction begins, so no durable commit ever runs at the deferred level.
    private func setFlush(_ flush: CommitFlush) throws(StoreFailure) {
        guard connectionFlush != flush else {
            return
        }
        try StatementRunner.script(flush.synchronousPragma(of: StoreFileKind.accountStore.durability, syncs: syncs), on: connection)
        connectionFlush = flush
    }

    /// Puts the file's own level back after a deferred commit, so the durability report reads it between transactions;
    /// a failure is logged and left to the next durable write, which sets it before it begins or throws.
    private func restoreFlush() {
        do {
            try setFlush(.durable)
        } catch {
            Log.store.error("the writer could not restore its synchronous level: \(cases: error)")
        }
    }

    /// The fence check: the stored generation must equal the lease's (backbone 3.2).
    private func checkFence() throws(StoreFailure) {
        let raw = try CoreQueries.single(StatementRunner.rows(CoreWriterQuery.generation, NoBindings(), on: connection))
        guard raw != generation.value else {
            return
        }
        let found: OwnershipGeneration
        do {
            found = try OwnershipGeneration(raw)
        } catch {
            throw .corruptRow(RowLocation(module: .core, column: "generation", defect: .outOfRange))
        }
        state = .revoked(found: found)
        Signposts.emit(.ownershipFenced)
        Log.ownership.fault(
            "writer fenced: generation \(self.generation.value, privacy: .public), store holds \(found.value, privacy: .public)"
        )
        throw .fenced(expected: generation, found: found)
    }

    /// `commit_seq + 1` inside the transaction, returning the new value.
    private func advanceCommitSeq() throws(StoreFailure) -> CommitSeq {
        let raw = try CoreQueries.single(
            StatementRunner.rows(CoreWriterQuery.advanceCommitSeq, NoBindings(), on: connection))
        do {
            return try CommitSeq(raw)
        } catch {
            throw .corruptRow(RowLocation(module: .core, column: "commit_seq", defect: .outOfRange))
        }
    }

    /// Ends the transaction without its effects; a failure here leaves the connection to SQLite's own
    /// rollback when it is next used or closed.
    private func rollBack() {
        guard case .inTransaction = connection.transactionState else {
            return
        }
        do {
            try StatementRunner.script("ROLLBACK", on: connection)
        } catch {
            Log.store.error("rollback failed: \(cases: error)")
        }
    }
}

/// What `releaseRetainingLock()` handed over.
package enum LockRetention: Sendable {
    /// The writer was active: its lock, still held.
    case retained(RetainedOwnerLock)
    /// The writer was already released or fenced: no lock is held.
    case alreadyReleased
}

/// `owner.lock` held after its writer closed (change record of W9.1): proof that no writer of the store exists in
/// this process, released exactly once by `release()` or when the last reference goes.
package final class RetainedOwnerLock: Sendable {
    /// The store the lock covers.
    package let store: StoreLocation
    /// The generation of the writer that held it.
    package let generation: OwnershipGeneration
    /// The open, locked `owner.lock`.
    private let lock: LockDescriptor

    /// A held lock.
    init(store: StoreLocation, generation: OwnershipGeneration, lock: LockDescriptor) {
        self.store = store
        self.generation = generation
        self.lock = lock
    }

    /// Unlocks and closes the lock file; later calls do nothing.
    package func release() {
        lock.release()
        Log.ownership.notice("released a retained store lock: generation \(self.generation.value, privacy: .public)")
    }
}

/// Whether a writer may still write.
private enum WriterState {
    /// The lease's generation is current as far as this writer knows.
    case active
    /// Fenced (another generation was found) or released; never writes again.
    case revoked(found: OwnershipGeneration)
}

package struct AppliedSchemaWork: Sendable {
    package let module: SchemaModuleID
    package let kind: AppliedSchemaWorkKind
    /// SQLite VM steps before commit, for checking how upgrade work scales with store size.
    package let statementSteps: Int64
}

package enum AppliedSchemaWorkKind: Sendable, Equatable {
    case created(SchemaVersion)
    case stepped(from: SchemaVersion)
}
