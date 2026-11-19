package import FabricCore
package import FabricSQLite
package import Foundation
internal import os
internal import Synchronization

/// The automatic checkpoint of one database file, moved off the commit path (DC 2.1, 16; backbone 5.2; Law 11;
/// CR-W5-1).
///
/// Every writer connection runs with `wal_autocheckpoint = 0` and reports the size of the write-ahead log after each of
/// its commits through its WAL hook (`SQLiteConnection.observeWALCommits`). Once the log holds the policy's threshold
/// of frames, the commit that crossed it only marks a pass as scheduled and returns; the pass, one `PRAGMA
/// wal_checkpoint(PASSIVE)`, runs on this checkpointer's own connection (`busy_timeout = 0`) and serial dispatch queue,
/// between the writer's transactions. `PASSIVE` never waits for the writer or a reader and never makes them wait: it
/// copies the frames no open reader still needs and leaves the rest to the next pass. Once a pass has copied every
/// frame, the writer's next transaction restarts the log from its beginning, and the writer's `journal_size_limit` (64
/// MiB) truncates a log file that grew beyond it, so under sustained writes the log stays near the threshold. A log a
/// reader pins keeps growing until the reader finishes, as it would under SQLite's own automatic checkpoint. `TRUNCATE`
/// stays with the compaction job (`WALCheckpointer`).
///
/// A writer that attaches the search file (`search`, search engine options 4.1) reports that file's log too; with
/// `SearchCheckpoint.attach`, the checkpoint connection attaches it the same way and a `search` log over the
/// threshold gets its own pass, `PRAGMA search.wal_checkpoint(PASSIVE)`. Without it, the search file's commits are
/// ignored here and never schedule a pass of the store's file.
///
/// ```swift
/// let checkpointer = BackgroundCheckpointer(file: url, kind: .registry, grant: .sharedFile, profile: .app, policy: .standard)
/// try connection.observeWALCommits { schema, frames in checkpointer.committed(schema, frames) }
/// // ...
/// checkpointer.stop()   // when the writer closes
/// ```
package final class BackgroundCheckpointer: Sendable {
    /// The serial queue the passes run on, so a pass blocks neither the writer's queue nor the cooperative pool.
    private let queue: DispatchSerialQueue
    /// The database file.
    private let file: URL
    /// Opens the checkpoint connection with the file's settings.
    private let opener: ConnectionOpener
    /// What lets the checkpoint connection write the file.
    private let grant: WriteGrant
    /// When a pass runs.
    private let policy: CheckpointPolicy
    /// Whether a pass is scheduled; shared with the writer's thread, which only ever holds it briefly.
    private let demand = Mutex(CheckpointDemand())
    /// The checkpoint connection and the passes run so far; used only on `queue`.
    private let link = Mutex(CheckpointLink())
    /// Whether the search file is checkpointed too, and how its checkpoint connection attaches it.
    private let search: SearchCheckpoint
    /// Whether a pass of the search file's log is scheduled.
    private let searchDemand = Mutex(CheckpointDemand())
    /// Who learns which commits a pass of the file's own log made durable.
    private let observer: (any CheckpointObserver)?
    /// Told, on the checkpointer's queue, each new `checkpointedCommit` a pass of the search file's log recorded: the
    /// search writer drains once more, so what became durable leaves the outbox and the eviction hold even when no
    /// commit follows. It must return at once (hand the work to another task).
    private let searchCheckpointed: (@Sendable (Int64) -> Void)?

    /// A checkpointer of `file`, a file of `kind`, opened with `profile`'s sizes; its connection counts in `census`.
    package init(
        file: URL, kind: StoreFileKind, grant: WriteGrant, profile: ConnectionProfile, policy: CheckpointPolicy,
        census: ResourceCensus = .standalone(), search: SearchCheckpoint = .none, observer: (any CheckpointObserver)? = nil,
        searchCheckpointed: (@Sendable (Int64) -> Void)? = nil
    ) {
        self.observer = observer
        self.searchCheckpointed = searchCheckpointed
        self.file = file
        self.grant = grant
        self.search = search
        opener = ConnectionOpener(kind: kind, profile: profile, census: census, searchFile: search.sealedFile)
        self.policy = policy
        queue = DispatchSerialQueue(label: "app.fabric.store.checkpoint")
    }

    /// A checkpointer of `file` attached to `writer`'s WAL hook; the writer must already hold its pragmas,
    /// because `PRAGMA wal_autocheckpoint` would replace the hook.
    static func attached(
        to writer: SQLiteConnection, file: URL, kind: StoreFileKind, grant: WriteGrant, profile: ConnectionProfile,
        policy: CheckpointPolicy, census: ResourceCensus, search: SearchCheckpoint = .none,
        observer: (any CheckpointObserver)? = nil, searchCheckpointed: (@Sendable (Int64) -> Void)? = nil
    ) throws(StoreFailure) -> BackgroundCheckpointer {
        let checkpointer = BackgroundCheckpointer(
            file: file, kind: kind, grant: grant, profile: profile, policy: policy, census: census, search: search,
            observer: observer, searchCheckpointed: searchCheckpointed)
        do {
            try writer.observeWALCommits { schema, frames in checkpointer.committed(schema, frames) }
        } catch {
            throw StoreFailure(error)
        }
        return checkpointer
    }

    /// The observer a writer's WAL hook calls after each commit, on the committing thread: when the log of `schema`
    /// holds at least the threshold and no pass of it is scheduled, queues one, and returns at once. The search file's
    /// log is followed only under `SearchCheckpoint.attach` or `.sealed`; any other attached file is not this
    /// checkpointer's.
    package func committed(_ schema: WALSchema, _ frames: WALFrameCount) {
        switch (schema, search) {
        case (.main, _):
            guard demand.withLock({ $0.observe(frames, under: policy) }) else {
                return
            }
            queue.async { self.pass() }
        case (.attached(let name), .attach) where name == SearchFileModule.schemaName,
            (.attached(let name), .sealed) where name == SearchFileModule.schemaName:
            guard searchDemand.withLock({ $0.observe(frames, under: policy) }) else {
                return
            }
            queue.async { self.searchPass() }
        case (.attached, _):
            return
        }
    }

    /// Waits until every pass queued so far has ended, and returns what the checkpointer has done; a pass is
    /// queued inside the commit that schedules it, so after a write returns its pass is already ahead. The passes run
    /// on the checkpointer's dispatch queue, outside every tracked task, so the wait is an external one (backbone 3.7).
    package func settled() async -> CheckpointHistory {
        await ExternalWait.wait(on: "store.checkpoint") { (resumer: TrackedResumer<Void, Never>) in
            queue.async { resumer.resume(returning: ()) }
        }
        let largest = demand.withLock { $0.largest.frames }
        return link.withLock {
            CheckpointHistory(
                passes: $0.passes, lastPass: $0.lastPass, largestLogFrames: largest, searchPasses: $0.searchPasses,
                lastSearchPass: $0.lastSearchPass, searchCheckpointedCommit: $0.checkpointedCommit,
                searchCheckpointedMoveBatch: $0.checkpointedMoveBatch)
        }
    }

    /// Runs one pass of the file's own log now, after every pass queued before it, whatever the policy, and returns
    /// what it did: the search outbox's power-cut matrix checkpoints at fixed steps under `CheckpointPolicy.manual`, so
    /// both runs of the matrix make the same calls.
    package func passNow() async -> CheckpointHistory {
        queue.async { self.pass() }
        return await settled()
    }

    /// Attempts a passive pass of the search log even below the automatic threshold. The move reads the recorded
    /// batch afterwards and retries if a reader pinned the log.
    package func searchPassNow() async {
        queue.async { self.searchPass(scheduled: false) }
        _ = await settled()
    }

    /// Stops scheduling passes and closes the checkpoint connection after a running pass; never waits.
    package func stop() {
        demand.withLock { $0.stop() }
        searchDemand.withLock { $0.stop() }
        queue.async { self.link.withLock { $0.close() } }
    }

    /// One `PASSIVE` pass, then the end of the scheduled demand; nothing runs once the writer has stopped.
    private func pass() {
        if !demand.withLock({ $0.isStopped }) {
            let mark = observer?.checkpointStarting()
            let outcome = link.withLock { link in
                link.pass(file, opener: opener, grant: grant, search: search)
                return link.lastPass
            }
            if let mark, case .copied(let copied)? = outcome, copied.copiedFrames == copied.logFrames {
                observer?.checkpointMadeDurable(mark)
            }
        }
        demand.withLock { $0.finishPass() }
    }

    /// One `PASSIVE` pass of the search file's log, then the end of its scheduled demand.
    private func searchPass(scheduled: Bool = true) {
        if !searchDemand.withLock({ $0.isStopped }) {
            let recorded = link.withLock { link -> Int64? in
                let before = link.checkpointedCommit
                link.searchPass(file, opener: opener, grant: grant, search: search)
                return link.checkpointedCommit == before ? nil : link.checkpointedCommit
            }
            if let recorded {
                searchCheckpointed?(recorded)
            }
        }
        if scheduled {
            searchDemand.withLock { $0.finishPass() }
        }
    }
}

/// The checkpoint connection, opened by the first pass, with what the passes did.
private struct CheckpointLink: ~Copyable {
    /// The connection, once opened.
    private var connection: SQLiteConnection?
    /// Passes run.
    private(set) var passes = 0
    /// The result of the last pass.
    private(set) var lastPass: PassiveCheckpointOutcome?
    /// Passes of the search file's log run.
    private(set) var searchPasses = 0
    /// The result of the last pass of the search file's log.
    private(set) var lastSearchPass: PassiveCheckpointOutcome?
    /// The layer's count already added to `search_meta.sealedWrites` by this checkpointer.
    private var reportedSealedWrites: UInt64 = 0
    /// The last `checkpointedCommit` this checkpointer recorded.
    private(set) var checkpointedCommit: Int64?
    /// The last `checkpointedMoveBatch` this checkpointer recorded.
    private(set) var checkpointedMoveBatch: Int64?

    /// Runs one pass on `file`, opening the connection with `opener` on first use.
    mutating func pass(_ file: URL, opener: ConnectionOpener, grant: WriteGrant, search: SearchCheckpoint) {
        passes += 1
        lastPass = runPassive(.passive, file, opener: opener, grant: grant, search: search)
    }

    /// Runs one pass of the search file's log through the same connection. Just before it, reads the file's
    /// `appliedCommit`; when the pass copies every frame, every change up to that commit is in the database file, so it
    /// records that commit as `checkpointedCommit`, the bound up to which the writer may delete outbox rows (search
    /// engine options 4.4), and the move's `moveBatch` read beside it as `checkpointedMoveBatch`, the batch up to which
    /// the store may mirror a conversation the move finished as moved (search-spec-proposal.md#the-search-engine-contract). Then adds the layer's sealed writes since the last report to `sealedWrites` (DC 2.8.4), so
    /// a kill loses at most the writes since the last pass. A pass that did not run records nothing. Both values are
    /// written to the search file's log; a power cut that loses them only leaves them lower, which is safe.
    mutating func searchPass(_ file: URL, opener: ConnectionOpener, grant: WriteGrant, search: SearchCheckpoint) {
        searchPasses += 1
        var applied: Int64?
        var moveBatch: Int64?
        if let opened = try? openedConnection(file, opener: opener, grant: grant, search: search) {
            applied = (try? StatementRunner.rows(SearchMetaQuery.appliedCommit, NoBindings(), on: opened))?.first?.value
            moveBatch = (try? StatementRunner.rows(SearchMetaQuery.moveBatch, NoBindings(), on: opened))?.first?.value
        }
        lastSearchPass = runPassive(.passiveSearch, file, opener: opener, grant: grant, search: search)
        guard case .copied(let pass) = lastSearchPass, let sealedWrites = search.sealedWrites, let connection else {
            return
        }
        do {
            if pass.copiedFrames == pass.logFrames, let applied {
                try StatementRunner.run(SearchMetaStatement.checkpointedCommit, applied, on: connection)
                checkpointedCommit = applied
            }
            if pass.copiedFrames == pass.logFrames, let moveBatch {
                try StatementRunner.run(SearchMetaStatement.checkpointedMoveBatch, moveBatch, on: connection)
                checkpointedMoveBatch = moveBatch
            }
            if let count = sealedWrites(), count > reportedSealedWrites {
                try StatementRunner.run(
                    SealedWritesStatement.add, Int64(clamping: count - reportedSealedWrites), on: connection)
                reportedSealedWrites = count
            }
        } catch {
            Log.store.error("search file's checkpoint facts not stored: \(cases: error)")
        }
    }

    /// Closes the connection.
    mutating func close() {
        connection?.close()
        connection = nil
    }

    /// The checkpoint connection, opened on first use, with the search file attached under `SearchCheckpoint.attach`
    /// (by its closure) or `.sealed` (by the opener, through the sealed layer).
    private mutating func openedConnection(
        _ file: URL, opener: ConnectionOpener, grant: WriteGrant, search: SearchCheckpoint
    ) throws(StoreFailure) -> SQLiteConnection {
        if let connection {
            return connection
        }
        let opened = try opener.open(file, as: .checkpoint(grant))
        if case .attach(let attachment) = search {
            do {
                try attachment.attach(opened)
            } catch {
                opened.close()
                throw StoreFailure(error)
            }
        }
        connection = opened
        return opened
    }

    /// Runs `query`, a `PASSIVE` checkpoint; another checkpoint holding the log (the compaction job's `TRUNCATE`)
    /// makes the pass `deferred`, and any other failure is logged and left to the next pass.
    private mutating func runPassive(
        _ query: PassiveCheckpointQuery, _ file: URL, opener: ConnectionOpener, grant: WriteGrant, search: SearchCheckpoint
    ) -> PassiveCheckpointOutcome {
        do {
            let opened = try openedConnection(file, opener: opener, grant: grant, search: search)
            guard let row = try StatementRunner.rows(query, NoBindings(), on: opened).first else {
                return .deferred
            }
            return .copied(PassiveCheckpointPass(logFrames: row.logFrames, copiedFrames: row.copiedFrames))
        } catch .busy {
            return .deferred
        } catch {
            Log.store.error("background checkpoint failed: \(cases: error)")
            return .failed
        }
    }
}

/// When a writer's write-ahead log is checkpointed in the background (DC 2.1).
package enum CheckpointPolicy: Sendable, Hashable {
    /// A `PASSIVE` pass once the log holds at least this many frames.
    case passive(after: CheckpointThreshold)
    /// No automatic pass at all; only the compaction job's `TRUNCATE` and closing the last connection
    /// checkpoint (tests that show a commit never checkpoints).
    case manual

    /// A pass every 4,000 frames (16 MiB of 4 KiB pages), see `CheckpointThreshold.standard`.
    package static let standard = CheckpointPolicy.passive(after: .standard)
}

/// The number of WAL frames that schedules a background pass; always positive.
package struct CheckpointThreshold: Sendable, Hashable {
    /// The frames.
    package let frames: Int64

    /// A threshold of `frames`; zero or fewer is refused.
    package init(frames: Int64) throws(CheckpointThresholdError) {
        guard frames > 0 else {
            throw .notPositive(frames)
        }
        self.frames = frames
    }

    /// A threshold known to be positive.
    private init(positive frames: Int64) {
        self.frames = frames
    }

    /// 4,000 frames, 16 MiB of 4 KiB pages (DC 2.1).
    ///
    /// Each pass ends with one `F_FULLFSYNC` of the database file (`checkpoint_fullfsync = 1`), which costs
    /// milliseconds on Apple storage, so a pass per 16 MiB keeps flushes rare even through a repair or a large
    /// catch-up; the log stays a quarter of `journal_size_limit` (64 MiB), which leaves room for the frames
    /// committed while a pass runs or while a short reader pins the log; and readers look pages up in a
    /// wal-index of at most a few hundred KiB. Off the commit path its size no longer adds to any transaction.
    package static let standard = CheckpointThreshold(positive: 4_000)
}

/// Why a checkpoint threshold was refused.
package enum CheckpointThresholdError: Error, Sendable, Equatable {
    /// The threshold was zero or negative.
    case notPositive(Int64)
}

/// What a background checkpointer has done (tests and diagnostics).
package struct CheckpointHistory: Sendable, Equatable {
    /// Passes run.
    package let passes: Int
    /// The result of the last pass.
    package let lastPass: PassiveCheckpointOutcome?
    /// The most frames a commit reported in the log.
    package let largestLogFrames: Int64
    /// Passes of the search file's log run.
    package let searchPasses: Int
    /// The result of the last pass of the search file's log.
    package let lastSearchPass: PassiveCheckpointOutcome?
    /// The last `checkpointedCommit` recorded in the search file.
    package let searchCheckpointedCommit: Int64?
    /// The last `checkpointedMoveBatch` recorded in the search file.
    package let searchCheckpointedMoveBatch: Int64?
}

/// Whether a background checkpointer also checkpoints the search file attached to its writer (search engine options
/// 4.1; DC 2.8).
package enum SearchCheckpoint: Sendable {
    /// No: the writer attaches no search file, or another component checkpoints it.
    case none
    /// Yes, with the search file's attachment.
    case attach(SearchCheckpointAttachment)
    /// Yes, the account's sealed search file: the checkpoint connection opens through the sealed layer with the file
    /// attached for writing, as every store connection does (`ConnectionOpener`), and the sealed writes are the layer's
    /// count of the file's sealed pages (`SealedPageVFS.work(file:)`). The search side's writing connection
    /// (`SearchFileConnection`) follows its log this way.
    case sealed(SearchFileAttachment)

    /// The sealed file the checkpoint connection's opener attaches, under `.sealed`.
    var sealedFile: SearchFileAttachment? {
        guard case .sealed(let attachment) = self else {
            return nil
        }
        return attachment
    }

    /// The file layer's count of the file's sealed page writes, when the search file is followed.
    var sealedWrites: (@Sendable () -> UInt64?)? {
        switch self {
        case .none: nil
        case .attach(let attachment): attachment.sealedWrites
        case .sealed(let attachment):
            { SealedPageVFS.work(file: attachment.file).map { UInt64(clamping: $0.pagesSealed) } }
        }
    }
}

/// How the checkpoint connection reaches the search file, and the file layer's count of its sealed page writes.
package struct SearchCheckpointAttachment: Sendable {
    /// Attaches the search file as `search` to the checkpoint connection, through the file layer, as it does for every
    /// store connection (`SearchFileAttachment`).
    let attach: @Sendable (SQLiteConnection) throws(SQLiteFailure) -> Void
    /// The layer's count of the file's sealed page writes since it was registered (`SealedPageVFS.work(file:)`), or
    /// nil when it has none.
    let sealedWrites: @Sendable () -> UInt64?

    /// An attachment from its parts.
    package init(
        attach: @escaping @Sendable (SQLiteConnection) throws(SQLiteFailure) -> Void,
        sealedWrites: @escaping @Sendable () -> UInt64?
    ) {
        self.attach = attach
        self.sealedWrites = sealedWrites
    }
}

/// Learns which of a writer's commits a background pass made durable (the search outbox, search engine options 4.4:
/// its rows may go only once the search file's database file holds their changes).
///
/// Before a pass the checkpointer asks for a mark, a value naming what the writer has committed so far; after a pass
/// that copied every frame of the log into the database file, which `checkpoint_fullfsync` syncs, it hands the mark
/// back: everything committed before the mark was taken now survives a power cut. A pass that copied less hands
/// nothing back.
package protocol CheckpointObserver: Sendable {
    /// The mark of what is committed now, or nil to learn nothing from this pass.
    func checkpointStarting() -> Int64?
    /// Every commit made before `mark` was taken is in the synced database file.
    func checkpointMadeDurable(_ mark: Int64)
}

/// The result of one background pass.
package enum PassiveCheckpointOutcome: Sendable, Equatable {
    /// The pass ran: the log held `logFrames`, of which `copiedFrames` are now in the database file.
    case copied(PassiveCheckpointPass)
    /// Another checkpoint held the log; the next pass retries.
    case deferred
    /// The pass failed (logged); the next pass retries.
    case failed
}

/// The frame counts `PRAGMA wal_checkpoint(PASSIVE)` reports.
package struct PassiveCheckpointPass: Sendable, Equatable {
    /// Frames in the log.
    package let logFrames: Int64
    /// Frames copied into the database file, by this pass or earlier ones.
    package let copiedFrames: Int64
}

/// Whether a pass is scheduled; guarded by the checkpointer's mutex.
private struct CheckpointDemand {
    /// Where the schedule stands.
    private var phase = DemandPhase.idle
    /// The largest log a commit reported.
    private(set) var largest = WALFrameCount(frames: 0)

    /// Whether the writer stopped the checkpointer.
    var isStopped: Bool {
        switch phase {
        case .stopped: true
        case .idle, .scheduled: false
        }
    }

    /// Records a commit's log size; true when it schedules a pass.
    mutating func observe(_ frames: WALFrameCount, under policy: CheckpointPolicy) -> Bool {
        largest = max(largest, frames)
        switch (phase, policy) {
        case (.idle, .passive(let threshold)) where frames.frames >= threshold.frames:
            phase = .scheduled
            return true
        case (.idle, .passive), (.idle, .manual), (.scheduled, _), (.stopped, _):
            return false
        }
    }

    /// Ends the scheduled pass.
    mutating func finishPass() {
        switch phase {
        case .scheduled: phase = .idle
        case .idle, .stopped: break
        }
    }

    /// Schedules nothing more.
    mutating func stop() {
        phase = .stopped
    }
}

/// Where a checkpointer's schedule stands.
private enum DemandPhase {
    /// No pass is scheduled.
    case idle
    /// A pass is scheduled or running.
    case scheduled
    /// The writer closed; no pass will be scheduled again.
    case stopped
}

/// The search file's `appliedCommit` and `moveBatch`, read on the checkpoint connection just before a pass of its log.
private enum SearchMetaQuery: StoreQuery {
    /// `appliedCommit`.
    case appliedCommit
    /// `moveBatch`.
    case moveBatch

    /// No parameters.
    typealias Bindings = NoBindings
    /// The value.
    typealias Row = SearchMetaInteger

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .appliedCommit: "SELECT value FROM search.search_meta WHERE key = 'appliedCommit'"
        case .moveBatch: "SELECT value FROM search.search_meta WHERE key = 'moveBatch'"
        }
    }
    /// The search file's module.
    var module: SchemaModuleID { .searchFile }
}

/// An integer value of `search_meta`.
private struct SearchMetaInteger: SQLRowDecodable, Sendable {
    /// The value.
    let value: Int64

    /// Decodes `value`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        value = try row.int64(0)
    }
}

/// Records the search file's `checkpointedCommit` or `checkpointedMoveBatch`, never lowering it.
private enum SearchMetaStatement: StoreStatement {
    /// `checkpointedCommit`.
    case checkpointedCommit
    /// `checkpointedMoveBatch`.
    case checkpointedMoveBatch

    /// The commit.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .checkpointedCommit:
            """
            INSERT INTO search.search_meta (key, value) VALUES ('checkpointedCommit', ?1)
            ON CONFLICT (key) DO UPDATE SET value = max(value, excluded.value)
            """
        case .checkpointedMoveBatch:
            """
            INSERT INTO search.search_meta (key, value) VALUES ('checkpointedMoveBatch', ?1)
            ON CONFLICT (key) DO UPDATE SET value = max(value, excluded.value)
            """
        }
    }
    /// The search file's module.
    var module: SchemaModuleID { .searchFile }
}

/// Adds the file layer's sealed writes since the last report to the search file's `search_meta.sealedWrites`
/// (DC 2.8.4), on the checkpoint connection that has the file attached.
private enum SealedWritesStatement: StoreStatement {
    /// Adds the bound count.
    case add

    /// The count to add.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO search.search_meta (key, value) VALUES ('sealedWrites', ?1)
        ON CONFLICT (key) DO UPDATE SET value = value + excluded.value
        """
    }
    /// The search file's module.
    var module: SchemaModuleID { .searchFile }
}

/// The row `PRAGMA wal_checkpoint` returns.
private struct PassiveCheckpointRow: SQLRowDecodable, Sendable {
    /// Frames in the log.
    let logFrames: Int64
    /// Frames copied into the database file.
    let copiedFrames: Int64

    /// Decodes `busy, log, checkpointed`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        logFrames = try row.int64(1)
        copiedFrames = try row.int64(2)
    }
}

/// The background checkpoint pragma.
private enum PassiveCheckpointQuery: StoreQuery {
    /// `PASSIVE` mode on the store's file.
    case passive
    /// `PASSIVE` mode on the attached search file.
    case passiveSearch

    /// No parameters.
    typealias Bindings = NoBindings
    /// The result row.
    typealias Row = PassiveCheckpointRow

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .passive: "PRAGMA wal_checkpoint(PASSIVE)"
        case .passiveSearch: "PRAGMA search.wal_checkpoint(PASSIVE)"
        }
    }
    /// The core module, or the search file's.
    var module: SchemaModuleID {
        switch self {
        case .passive: .core
        case .passiveSearch: .searchFile
        }
    }
}
