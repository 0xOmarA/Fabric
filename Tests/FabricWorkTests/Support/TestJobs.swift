import FabricCore
import FabricStore
import FabricWork
import Synchronization

/// A deferred job that drains its marks two at a time, recording one effect per item (DC 5.5).
///
/// `beforeCommit` runs once, during the first chunk's off-transaction work, so a test can change the inputs
/// between `prepareChunk` and `commit`; the commit then finds the marks changed and discards the chunk.
struct MarkDrainJob<Name: JobIdentity>: DeferredJob {
    /// The job's name.
    static var name: JobName { Name.name }
    /// The job's drain policy.
    static var drainPolicy: DrainPolicy { Name.drainPolicy }
    /// The job's priority.
    static var priority: JobPriority { Name.priority }

    /// Work to run once before the first commit.
    let beforeCommit: OneShot

    /// Reads the two most urgent marks and how many marks exist.
    func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<MarkChunk> {
        let marks = try JobMarks.next(job: Self.name, limit: 2, in: snapshot)
        guard !marks.isEmpty else {
            return .drained
        }
        return .chunk(MarkChunk(items: marks.map(\.item), totalMarks: try JobMarks.next(job: Self.name, limit: 1_000, in: snapshot).count))
    }

    /// Runs the one-shot hook, if any.
    func compute(_ plan: MarkChunk) async throws(JobFailure) -> MarkChunk {
        await beforeCommit.run()
        return plan
    }

    /// Discards the chunk when the marks changed since `prepareChunk`; otherwise records and removes them.
    func commit(_ output: MarkChunk, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        guard try JobMarks.next(job: Self.name, limit: 1_000, in: txn).count == output.totalMarks else {
            return .discardedStale
        }
        for item in output.items {
            try JobMarks.remove(job: Self.name, item: item, in: &txn)
            try txn.execute(
                EffectStatement.insert, "\(Self.name.rawValue):\(String(decoding: item, as: UTF8.self))",
                effect: .bookkeeping)
        }
        return .progressed(processed: output.items.count)
    }
}

/// `MarkDrainJob<UrgentJob>` whose first transaction fails after its commit body returned, as a writer whose commit
/// fails would, and which records every body that ran and every chunk `committed` was told about.
struct CommitWatchingJob: DeferredJob {
    /// The inner job's name.
    static var name: JobName { UrgentJob.name }
    /// The inner job's policy.
    static var drainPolicy: DrainPolicy { UrgentJob.drainPolicy }
    /// The inner job's priority.
    static var priority: JobPriority { UrgentJob.priority }

    /// The job doing the work.
    let inner = MarkDrainJob<UrgentJob>(beforeCommit: .nothing)
    /// What ran.
    let record: CommitWatch

    /// Forwards.
    func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<MarkChunk> {
        try inner.prepareChunk(snapshot)
    }

    /// Forwards.
    func compute(_ plan: MarkChunk) async throws(JobFailure) -> MarkChunk {
        try await inner.compute(plan)
    }

    /// Runs the inner commit, then fails the first transaction.
    func commit(_ output: MarkChunk, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        let outcome = try inner.commit(output, in: &txn)
        if record.bodyRan() == 1 {
            throw .io(code: 5)
        }
        return outcome
    }

    /// Records the committed chunk's items.
    func committed(_ output: MarkChunk) {
        record.committed(output.items)
    }
}

/// The bodies and commits a `CommitWatchingJob` saw.
final class CommitWatch: Sendable {
    /// Bodies run, and the items of each committed chunk in order.
    private let state = Mutex(CommitWatchState())

    /// Nothing seen yet.
    init() {}

    /// Counts a body; returns how many ran, this one included.
    func bodyRan() -> Int {
        state.withLock { state in
            state.bodies += 1
            return state.bodies
        }
    }

    /// Records a committed chunk.
    func committed(_ items: [[UInt8]]) {
        state.withLock { $0.committed.append(items) }
    }

    /// How many bodies ran.
    var bodies: Int { state.withLock { $0.bodies } }
    /// The items of every committed chunk, in commit order.
    var commits: [[[UInt8]]] { state.withLock { $0.committed } }
}

/// What a `CommitWatch` holds.
private struct CommitWatchState: Sendable {
    /// Bodies run.
    var bodies = 0
    /// Committed chunks' items.
    var committed: [[[UInt8]]] = []
}

/// The name, policy and priority of a test job.
protocol JobIdentity: Sendable {
    /// The name.
    static var name: JobName { get }
    /// The drain policy.
    static var drainPolicy: DrainPolicy { get }
    /// The priority.
    static var priority: JobPriority { get }
}

/// An urgent job either role drains.
enum UrgentJob: JobIdentity {
    /// `urgentTest`.
    static let name = JobName("urgentTest")
    /// Either role.
    static let drainPolicy = DrainPolicy.anyOwner
    /// Level 1.
    static let priority = JobPriority.urgent
}

/// A low-priority job either role drains.
enum LowJob: JobIdentity {
    /// `lowTest`.
    static let name = JobName("lowTest")
    /// Either role.
    static let drainPolicy = DrainPolicy.anyOwner
    /// Level 5.
    static let priority = JobPriority.low
}

/// A job only the app drains.
enum AppOnlyJob: JobIdentity {
    /// `appOnlyTest`.
    static let name = JobName("appOnlyTest")
    /// The app only.
    static let drainPolicy = DrainPolicy.appOnly
    /// Level 3.
    static let priority = JobPriority.elevated
}

/// The inputs and output of one chunk.
struct MarkChunk: Sendable {
    /// The items of the chunk.
    let items: [[UInt8]]
    /// How many marks the job had when the chunk was prepared.
    let totalMarks: Int
}

/// Async work that runs at most once.
final class OneShot: Sendable {
    /// The work, until it ran.
    private let work: Mutex<(@Sendable () async -> Void)?>

    /// Work to run once.
    init(_ work: @escaping @Sendable () async -> Void) {
        self.work = Mutex(work)
    }

    /// No work.
    static var nothing: OneShot { OneShot {} }

    /// Runs the work the first time.
    func run() async {
        let pending = work.withLock { work in
            defer { work = nil }
            return work
        }
        await pending?()
    }
}

/// Holds a chunk's off-transaction work until the test releases it, so the test can act (cancel the drain) while that
/// chunk is in hand.
final class ChunkHold: Sendable {
    /// Signalled when the chunk's work starts waiting.
    private let held = AsyncStream<Void>.makeStream()
    /// Signalled by the test to let the chunk's work finish.
    private let released = AsyncStream<Void>.makeStream()

    /// A hold no chunk has reached.
    init() {}

    /// Called from the chunk's work: reports that the chunk is in hand and waits for `release()` (or for the drain's
    /// task to be cancelled, which ends the wait as well).
    func holdUntilReleased() async {
        held.continuation.yield()
        for await _ in released.stream {
            return
        }
    }

    /// Waits until a chunk's work is held.
    func waitUntilHeld() async {
        for await _ in held.stream {
            return
        }
    }

    /// Lets the held work finish.
    func release() {
        released.continuation.yield()
    }
}

/// Adds `count` marks of a job.
func addMarks(_ job: JobName, count: Int, owner: Owner) async throws {
    try await owner.write { txn throws(StoreFailure) in
        for index in 0..<count {
            try JobMarks.add(job: job, item: Array("item\(index)".utf8), priority: MarkPriority(Int64(index)), in: &txn)
        }
    }
}

/// The number of marks of a job.
func markCount(_ job: JobName, owner: Owner) async throws -> Int {
    try await owner.readers.read { snapshot throws(StoreFailure) in
        try JobMarks.next(job: job, limit: 1_000, in: snapshot).count
    }.value
}
