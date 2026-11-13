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
/// ```swift
/// let checkpointer = BackgroundCheckpointer(file: url, kind: .registry, grant: .sharedFile, profile: .app, policy: .standard)
/// try connection.observeWALCommits { frames in checkpointer.committed(frames) }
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

    /// A checkpointer of `file`, a file of `kind`, opened with `profile`'s sizes; its connection counts in `census`.
    package init(
        file: URL, kind: StoreFileKind, grant: WriteGrant, profile: ConnectionProfile, policy: CheckpointPolicy,
        census: ResourceCensus = .standalone()
    ) {
        self.file = file
        self.grant = grant
        opener = ConnectionOpener(kind: kind, profile: profile, census: census)
        self.policy = policy
        queue = DispatchSerialQueue(label: "app.fabric.store.checkpoint")
    }

    /// A checkpointer of `file` attached to `writer`'s WAL hook; the writer must already hold its pragmas,
    /// because `PRAGMA wal_autocheckpoint` would replace the hook.
    static func attached(
        to writer: SQLiteConnection, file: URL, kind: StoreFileKind, grant: WriteGrant, profile: ConnectionProfile,
        policy: CheckpointPolicy, census: ResourceCensus
    ) throws(StoreFailure) -> BackgroundCheckpointer {
        let checkpointer = BackgroundCheckpointer(file: file, kind: kind, grant: grant, profile: profile, policy: policy, census: census)
        do {
            try writer.observeWALCommits { frames in checkpointer.committed(frames) }
        } catch {
            throw StoreFailure(error)
        }
        return checkpointer
    }

    /// The observer a writer's WAL hook calls after each commit, on the committing thread: when the log holds
    /// at least the threshold and no pass is scheduled, queues one, and returns at once.
    package func committed(_ frames: WALFrameCount) {
        guard demand.withLock({ $0.observe(frames, under: policy) }) else {
            return
        }
        queue.async { self.pass() }
    }

    /// Waits until every pass queued so far has ended, and returns what the checkpointer has done; a pass is
    /// queued inside the commit that schedules it, so after a write returns its pass is already ahead. The passes run
    /// on the checkpointer's dispatch queue, outside every tracked task, so the wait is an external one (backbone 3.7).
    package func settled() async -> CheckpointHistory {
        await ExternalWait.wait(on: "store.checkpoint") { (resumer: TrackedResumer<Void, Never>) in
            queue.async { resumer.resume(returning: ()) }
        }
        let largest = demand.withLock { $0.largest.frames }
        return link.withLock { CheckpointHistory(passes: $0.passes, lastPass: $0.lastPass, largestLogFrames: largest) }
    }

    /// Stops scheduling passes and closes the checkpoint connection after a running pass; never waits.
    package func stop() {
        demand.withLock { $0.stop() }
        queue.async { self.link.withLock { $0.close() } }
    }

    /// One `PASSIVE` pass, then the end of the scheduled demand; nothing runs once the writer has stopped.
    private func pass() {
        if !demand.withLock({ $0.isStopped }) {
            link.withLock { $0.pass(file, opener: opener, grant: grant) }
        }
        demand.withLock { $0.finishPass() }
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

    /// Runs one pass on `file`, opening the connection with `opener` on first use.
    mutating func pass(_ file: URL, opener: ConnectionOpener, grant: WriteGrant) {
        passes += 1
        lastPass = runPassive(file, opener: opener, grant: grant)
    }

    /// Closes the connection.
    mutating func close() {
        connection?.close()
        connection = nil
    }

    /// The checkpoint connection, opened on first use.
    private mutating func openedConnection(_ file: URL, opener: ConnectionOpener, grant: WriteGrant) throws(StoreFailure)
        -> SQLiteConnection
    {
        if let connection {
            return connection
        }
        let opened = try opener.open(file, as: .checkpoint(grant))
        connection = opened
        return opened
    }

    /// Runs `PRAGMA wal_checkpoint(PASSIVE)`; another checkpoint holding the log (the compaction job's
    /// `TRUNCATE`) makes the pass `deferred`, and any other failure is logged and left to the next pass.
    private mutating func runPassive(_ file: URL, opener: ConnectionOpener, grant: WriteGrant) -> PassiveCheckpointOutcome {
        do {
            let opened = try openedConnection(file, opener: opener, grant: grant)
            guard let row = try StatementRunner.rows(PassiveCheckpointQuery.passive, NoBindings(), on: opened).first else {
                return .deferred
            }
            return .copied(PassiveCheckpointPass(logFrames: row.logFrames, copiedFrames: row.copiedFrames))
        } catch .busy {
            return .deferred
        } catch {
            Log.store.error("background checkpoint failed: \(String(describing: error), privacy: .public)")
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
    /// `PASSIVE` mode.
    case passive

    /// No parameters.
    typealias Bindings = NoBindings
    /// The result row.
    typealias Row = PassiveCheckpointRow

    /// The SQL.
    var sql: StaticString { "PRAGMA wal_checkpoint(PASSIVE)" }
    /// The core module.
    var module: SchemaModuleID { .core }
}
