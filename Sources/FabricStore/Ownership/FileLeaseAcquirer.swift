package import FabricCore
internal import FabricSQLite
internal import Foundation
internal import os

/// The acquisition protocol of backbone 3.2 over `flock` on `owner.lock` and the `ownership` generation.
///
/// Steps, on a dedicated thread: lock `owner.lock` (blocking or not), write the holder record, read the
/// schema catalog without writing (a module newer than this build fails `schemaTooNew` with nothing
/// written), check the lifecycle for the agent, bump the generation in a power-safe transaction, empty
/// `staging/spill/`, and hand back the lease. Any failure releases the lock before it is reported.
///
/// The caller waits at an external wait (backbone 3.7) whose source says who ends it: `store.lock` while the thread
/// does the local work (a lock attempt that does not wait, SQLite), which answers on its own, and
/// `holderWaitSource` while a waiting acquisition blocks for a holder that a first, non-blocking attempt found, which
/// only that holder ends. A manual host settles at the second and not the first (PN 4.4 `settle`).
///
/// The account directory is never created here: it is gone only once the logout journal moved it to its tombstone
/// (EI 1.11), so a missing directory, before the lock or after a wait for it, fails `accountDirectoryMissing` with
/// nothing created, held or written.
///
/// ```swift
/// let acquirer = FileLeaseAcquirer(modules: try .accountStore(registeredModules))
/// let lease = try await acquirer.acquire(store, as: .app, wait: .untilReleased)
/// let writer = try FencedWriter(store: store, lease: lease, registry: registry, sealing: keys, feed: feed)
/// ```
package struct FileLeaseAcquirer: LeaseAcquirer {
    /// The modules this build knows for account stores (including `core`).
    private let modules: SchemaModuleSet
    /// This build, compared with the catalog's floors.
    private let build: BuildNumber
    /// This run's pid and instance, written into the holder record and the `ownership` row.
    private let process: ProcessIdentity
    /// Where the inspection and generation-bump connections count (backbone 6.4).
    private let census: ResourceCensus

    /// An acquirer for a build with the given account-store modules, acquiring as `process` (a composition passes its
    /// own, `RuntimeEnvironment.process`; the default is this process) and counting its connections in `census` (a
    /// composition passes its own, the default is a census nobody reads).
    package init(
        modules: SchemaModuleSet, build: BuildNumber = BuildIdentity.buildNumber,
        process: ProcessIdentity = .current, census: ResourceCensus = .standalone()
    ) {
        self.census = census
        self.modules = modules
        self.build = build
        self.process = process
    }

    /// Waits for the lock, then bumps the generation in a power-safe transaction.
    package func acquire(_ store: StoreLocation, as role: ProcessRole, wait: LockWait)
        async throws(OwnershipFailure) -> OwnershipLease
    {
        let interval = Signposts.begin(.ownershipAcquire)
        defer { interval.end() }
        let outcome = await acquisition(store, as: role, wait: wait)
        switch outcome {
        case .acquired(let lock, let generation):
            Log.ownership.notice(
                "acquired store ownership: generation \(generation.value, privacy: .public), role \(role.rawValue, privacy: .public)"
            )
            return OwnershipLease(store: store, generation: generation, role: role, lock: lock)
        case .failed(let failure):
            throw failure
        }
    }

    /// The source a waiting acquisition is listed under in an activity snapshot while another holder has `owner.lock`.
    package static let holderWaitSource = "store.lockHolder"

    /// The protocol on dedicated threads: one attempt that does not wait, and for `untilReleased` when the lock is held,
    /// a wait for the holder and the rest of the protocol after it.
    private func acquisition(_ store: StoreLocation, as role: ProcessRole, wait: LockWait) async -> AcquisitionOutcome {
        let first = await DedicatedThread.run(.localWork) { [self] in owning(store, as: role, attempt: LockFile.lock(store.paths.ownerLock, wait: .immediate)) }
        guard case .failed(.heldBy) = first, case .untilReleased = wait else {
            return first
        }
        /* Booked before the task parks and taken out of the book once it runs again, so the book never shows a wait
           whose task is already busy as gone, nor one about to end as still blocked by its holder. */
        let book = OwnerLockBook.kept
        let wait = book?.waitBegan(for: store.paths.ownerLock.path(percentEncoded: false), by: process)
        let attempt = await DedicatedThread.run(.holder) { LockFile.lock(store.paths.ownerLock, wait: .untilReleased) }
        if let book, let wait {
            book.waitEnded(wait)
        }
        return await DedicatedThread.run(.localWork) { [self] in owning(store, as: role, attempt: attempt) }
    }

    /// The protocol after the lock attempt `attempt`; blocks the calling thread on SQLite.
    private func owning(_ store: StoreLocation, as role: ProcessRole, attempt: LockAttempt) -> AcquisitionOutcome {
        let lock: LockDescriptor
        switch attempt {
        case .locked(let handle):
            lock = LockDescriptor(handle, path: store.paths.ownerLock.path(percentEncoded: false), holder: process)
            LockFile.writeRecord(
                HolderIdentity(pid: process.pid, role: role, build: build, instance: process.instance),
                to: handle)
        case .held(let record):
            return .failed(.heldBy(record))
        case .folderMissing:
            return .failed(.accountDirectoryMissing)
        case .failed(let failure):
            return .failed(.store(failure))
        }
        do {
            let generation = try checkAndBump(store, as: role, holding: lock)
            emptySpill(store.paths)
            prepareCacheDirectory(store.paths)
            return .acquired(lock, generation)
        } catch {
            lock.release()
            return .failed(error)
        }
    }

    /// Steps 3 and 4: the read-only schema and lifecycle checks, then the generation bump, followed by the generic
    /// crash point `lease.afterBump` (DC 20.3): a `fail` or `halt` there leaves the bumped generation in the file and
    /// releases the lock, as a kill before the lease was handed back would.
    private func checkAndBump(_ store: StoreLocation, as role: ProcessRole, holding lock: LockDescriptor) throws(OwnershipFailure)
        -> OwnershipGeneration
    {
        let opener = ConnectionOpener(kind: .accountStore, profile: ConnectionProfile(role), census: census)
        let inspection: Inspection
        do {
            inspection = try inspect(store, as: role, opener: opener)
        } catch {
            throw .store(error)
        }
        switch inspection {
        case .permitted:
            break
        case .schemaTooNew(let version):
            throw .schemaTooNew(version)
        case .notInitialized:
            throw .storeNotInitialized
        }
        do {
            let writer = try opener.open(store.paths.store, as: .writer(.owner(store.paths, lock)))
            defer { writer.close() }
            let generation = try bump(on: writer, as: role)
            try CrashSite.reach(CommitBoundary.leaseAfterBump(file: store.paths.store))
            return generation
        } catch {
            throw .store(error)
        }
    }

    /// Step 3 on a connection that cannot write the file: the catalog against this build, and for the agent
    /// the lifecycle (backbone 2.6: the agent owns only initialised stores).
    private func inspect(_ store: StoreLocation, as role: ProcessRole, opener: ConnectionOpener) throws(StoreFailure)
        -> Inspection
    {
        let connection = try opener.open(store.paths.store, as: .inspection)
        defer { connection.close() }
        let verdict = SchemaVerdict(
            records: try SchemaCatalog.records(on: connection), modules: modules, build: build,
            evolution: .ownerMigrated)
        switch verdict.access {
        case .writable:
            break
        case .readOnly(let version), .unreadable(let version):
            return .schemaTooNew(version)
        }
        let meta = try CoreQueries.single(StatementRunner.rows(StoreMetaSQL.metadata, NoBindings(), on: connection))
        switch (role, meta.lifecycle) {
        case (.agent, .creating), (.agent, .awaitingFirstSync), (.agent, .retired):
            return .notInitialized
        case (.agent, .initialized), (.app, _), (.host, _):
            return .permitted
        }
    }

    /// `BEGIN IMMEDIATE; UPDATE ownership SET generation = generation + 1 ...; COMMIT`, reading back the new
    /// generation (backbone 3.2 step 4, durable against power loss).
    private func bump(on connection: SQLiteConnection, as role: ProcessRole) throws(StoreFailure) -> OwnershipGeneration {
        try StatementRunner.script("BEGIN IMMEDIATE", on: connection)
        do {
            let raw = try CoreQueries.single(
                StatementRunner.rows(
                    StoreMetaSQL.bumpOwnership,
                    Parameters(role.rawValue, Int64(process.pid), build), on: connection))
            let generation = try Self.generation(raw)
            try StatementRunner.script("COMMIT", on: connection)
            return generation
        } catch {
            try? StatementRunner.script("ROLLBACK", on: connection)
            throw error
        }
    }

    /// A generation read back from the store.
    private static func generation(_ raw: Int64) throws(StoreFailure) -> OwnershipGeneration {
        do {
            return try OwnershipGeneration(raw)
        } catch {
            throw .corruptRow(RowLocation(module: .core, column: "generation", defect: .outOfRange))
        }
    }

    /// Makes the account's cache directory `<caches>/<AccountKey>/` when it is missing: the first acquisition after the
    /// store's creation, or one after the user or the system emptied the caches (backbone 3.1). This is the one place that
    /// makes it, and it runs under the lease: the logout wipe takes the lease before it retires the account directory and
    /// deletes the cache directory after that, and no acquisition succeeds once the account directory is gone, so the
    /// wipe's deletion is final. The media cache makes only the folders inside it. A failure is logged and leaves the
    /// media cache failing its writes cleanly until the next acquisition; the store itself does not need the directory.
    private func prepareCacheDirectory(_ paths: AccountPaths) {
        do {
            try FileManager.default.createDirectory(at: paths.cacheDirectory, withIntermediateDirectories: true)
        } catch {
            Log.ownership.error("could not make the account's cache directory: \(error.localizedDescription, privacy: .private)")
        }
    }

    /// Step 4's last part: deletes every file under `staging/spill/` (backbone 2.1). No committed row depends
    /// on a spill file and every reader refetches a missing one, so deleting is always safe; a failure is
    /// logged and leaves at most the previous owner's scratch behind.
    private func emptySpill(_ paths: AccountPaths) {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(at: paths.spill, includingPropertiesForKeys: nil) else {
            return
        }
        for entry in entries {
            do {
                try manager.removeItem(at: entry)
            } catch {
                Log.ownership.error("could not delete a spill file: \(error.localizedDescription, privacy: .private)")
            }
        }
    }
}

/// What the read-only inspection of step 3 found.
private enum Inspection {
    /// Acquisition may proceed.
    case permitted
    /// A module is newer than this build, or excludes it.
    case schemaTooNew(SchemaVersion)
    /// The agent met a store that is not initialised.
    case notInitialized
}

/// The result of the blocking part of an acquisition.
private enum AcquisitionOutcome: Sendable {
    /// The lock is held and the generation bumped.
    case acquired(LockDescriptor, OwnershipGeneration)
    /// The acquisition failed and holds nothing.
    case failed(OwnershipFailure)
}

/// Blocking work on a thread of its own, so `flock` waits and SQLite I/O never occupy the cooperative pool
/// (backbone 3.2, 6.1).
///
/// The caller waits at an external wait (backbone 3.7), so a tracked caller counts as idle meanwhile and a manual
/// clock never waits on the thread: a `flock` can wait for another process to let go of the lock, which no tracked
/// task of this process ends. The wait's source tells a manual host's `settle` whether only another holder ends it.
enum DedicatedThread {
    /// The source of local blocking work's wait (SQLite, a lock attempt that does not wait).
    static let waitSource = "store.lock"

    /// Runs `work` on a new thread and resumes with its result, waiting as `kind` says.
    /// The thread runs in the caller's crash scope (`CrashPoints.bound`), which a task-local value does not
    /// follow onto a new thread by itself.
    static func run<Result: Sendable>(_ kind: DedicatedWork, _ work: @escaping @Sendable () -> Result) async -> Result {
        let scoped = CrashPoints.bound(work)
        return await ExternalWait.wait(on: kind.source) { (resumer: TrackedResumer<Result, Never>) in
            let thread = Thread { resumer.resume(returning: scoped()) }
            thread.name = "app.fabric.store.lock"
            thread.start()
        }
    }
}

/// What a dedicated thread's work waits for, which names its external wait.
enum DedicatedWork {
    /// Local blocking work, which ends on its own (`store.lock`).
    case localWork
    /// A blocking `flock` for a lock another holder has (`FileLeaseAcquirer.holderWaitSource`), which only it ends.
    case holder

    /// The external wait's source.
    var source: String {
        switch self {
        case .localWork: DedicatedThread.waitSource
        case .holder: FileLeaseAcquirer.holderWaitSource
        }
    }
}
