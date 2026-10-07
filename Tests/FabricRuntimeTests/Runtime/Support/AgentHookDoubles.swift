import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import Synchronization

/// Activity assertions that count begins and ends by work, waking waiters on every end.
final class CountingActivity: ActivityAssertions {
    /// Begins and ends so far.
    private let counts = Mutex(ActivityCounts())
    /// Woken by every end.
    private let ended = WakeSignal()

    /// No assertion yet.
    init() {}

    /// The counts so far.
    var current: ActivityCounts {
        counts.withLock { $0 }
    }

    /// Counts the begin.
    func begin(_ work: AssertedWork) -> any HeldActivity {
        counts.withLock { $0.begins[work, default: 0] += 1 }
        return CountedHold(activity: self, work: work)
    }

    /// Counts an end of `work`.
    fileprivate func recordEnd(_ work: AssertedWork) {
        counts.withLock { $0.ends[work, default: 0] += 1 }
        ended.notify()
    }

    /// Returns once `work` has ended at least `count` times.
    func waitForEnds(of work: AssertedWork, _ count: Int) async {
        while !Task.isCancelled {
            let generation = ended.generation
            if current.ends[work, default: 0] >= count {
                return
            }
            await ended.wait(since: generation)
        }
    }
}

/// Begins and ends by work.
struct ActivityCounts: Sendable, Equatable {
    /// Begins.
    var begins: [AssertedWork: Int] = [:]
    /// Ends.
    var ends: [AssertedWork: Int] = [:]
}

/// One counted assertion, ended once.
private final class CountedHold: HeldActivity {
    /// The counter.
    private let activity: CountingActivity
    /// The work.
    private let work: AssertedWork
    /// Whether it ended.
    private let done = Mutex(false)

    /// A hold of `work`.
    init(activity: CountingActivity, work: AssertedWork) {
        self.activity = activity
        self.work = work
    }

    /// Counts the first end.
    func end() {
        let first = done.withLock { done in
            defer { done = true }
            return !done
        }
        if first {
            activity.recordEnd(work)
        }
    }
}

/// Counts safety passes, waking waiters on each.
final class CountingSafetyPasses: SafetyPassObserver {
    /// Passes so far.
    private let passes = Mutex(0)
    /// Woken by every pass.
    private let ran = WakeSignal()

    /// No pass yet.
    init() {}

    /// Passes so far.
    var count: Int {
        passes.withLock { $0 }
    }

    /// Counts the pass.
    func safetyPassRan() async {
        passes.withLock { $0 += 1 }
        ran.notify()
    }

    /// Returns once at least `count` passes ran.
    func waitFor(_ count: Int) async {
        while !Task.isCancelled {
            let generation = ran.generation
            if self.count >= count {
                return
            }
            await ran.wait(since: generation)
        }
    }
}

/// A data migration over `total` numbered items that touches no table and logs each chunk it runs.
struct CountingMigration: DataMigration {
    /// `test.counting`.
    static let id = DataMigrationJobID("test.counting")
    /// Nothing reads its items.
    static let readiness = DataJobReadiness.consumersCorrectMeanwhile

    /// The items.
    let total: Int64
    /// Items per chunk.
    let chunk: Int64
    /// Where chunks are logged.
    let log: ChunkLog

    /// The estimate is the item count.
    func estimateTotal(in txn: borrowing WriteTransaction) throws(StoreFailure) -> Int64 {
        total
    }

    /// Processes up to `chunk` items after the cursor.
    func migrateChunk(after cursor: MigrationCursor, in txn: inout WriteTransaction) throws(StoreFailure) -> DataMigrationChunk {
        let done: Int64 =
            switch cursor.key {
            case .after(let key): key
            case .beforeFirst, .notAKey: 0
            }
        let processed = min(chunk, total - done)
        log.record(processed, finished: done + processed == total)
        guard done + processed < total else {
            return .finished(processed: processed)
        }
        return .advanced(to: MigrationCursor(after: done + processed), processed: processed)
    }
}

/// The chunks a migration ran, in order, and whether it finished.
final class ChunkLog: Sendable {
    /// The chunk sizes and the finish.
    private let state = Mutex(ChunkRecord())
    /// Woken when the migration finished.
    private let finished = WakeSignal()

    /// No chunk yet.
    init() {}

    /// The record so far.
    var record: ChunkRecord {
        state.withLock { $0 }
    }

    /// Logs a chunk of `size` items.
    func record(_ size: Int64, finished done: Bool) {
        state.withLock { record in
            record.sizes.append(size)
            if done {
                record.finishes += 1
            }
        }
        if done {
            finished.notify()
        }
    }

    /// Returns once the migration finished.
    func waitForFinish() async {
        while !Task.isCancelled {
            let generation = finished.generation
            if record.finishes > 0 {
                return
            }
            await finished.wait(since: generation)
        }
    }
}

/// What a `ChunkLog` saw.
struct ChunkRecord: Sendable, Equatable {
    /// The chunk sizes, in order.
    var sizes: [Int64] = []
    /// The chunks that finished the migration.
    var finishes = 0
}
