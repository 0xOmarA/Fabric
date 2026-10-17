internal import FabricCore
package import FabricStore

/// The deferred jobs one account's runtime knows, with their drain policies (backbone 10.3).
///
/// ```swift
/// var jobs = DeferredJobRegistry()
/// try jobs.register(RecountJob())
/// let drain = JobDrain(writer: writer, readers: readers, jobs: jobs, role: .agent)
/// ```
package struct DeferredJobRegistry: Sendable {
    /// Jobs by name.
    private var jobs: [JobName: any ErasedDeferredJob] = [:]

    /// An empty registry.
    package init() {}

    /// Registers a job.
    package mutating func register<Job: DeferredJob>(_ job: Job) throws(JobRegistrationError) {
        guard jobs[Job.name] == nil else {
            throw .duplicateJob(Job.name)
        }
        jobs[Job.name] = JobBox(job: job)
    }

    /// The jobs a drain in `role` may run, most urgent first (then by name, so the order is stable).
    func eligible(for role: DrainRole) -> [any ErasedDeferredJob] {
        jobs.values.filter { $0.drainPolicy.admits(role) }.sorted { lhs, rhs in
            (lhs.priority, lhs.name.rawValue) < (rhs.priority, rhs.name.rawValue)
        }
    }
}

/// A deferred job with its associated types erased.
protocol ErasedDeferredJob: Sendable {
    /// The job's name.
    var name: JobName { get }
    /// Its drain policy.
    var drainPolicy: DrainPolicy { get }
    /// Its priority.
    var priority: JobPriority { get }
    /// Prepares, computes and commits one chunk.
    func runChunk(readers: ReaderPool, writer: FencedWriter, context: CommitContext) async -> ChunkRun
}

/// What one chunk attempt did.
enum ChunkRun: Sendable {
    /// No marks remain.
    case drained
    /// A chunk committed with this many items.
    case progressed(Int)
    /// The chunk's inputs changed; nothing was written.
    case stale
    /// The chunk's work failed.
    case computeFailed(JobFailure)
    /// The store failed.
    case storeFailed(StoreFailure)
}

/// The erasing box of one job.
struct JobBox<Job: DeferredJob>: ErasedDeferredJob {
    /// The job.
    let job: Job

    /// `Job.name`.
    var name: JobName { Job.name }
    /// `Job.drainPolicy`.
    var drainPolicy: DrainPolicy { Job.drainPolicy }
    /// `Job.priority`.
    var priority: JobPriority { Job.priority }

    /// Prepares from a snapshot, computes outside any transaction, commits in one `.job` transaction, and tells the
    /// job once that transaction committed.
    func runChunk(readers: ReaderPool, writer: FencedWriter, context: CommitContext) async -> ChunkRun {
        let planning: JobChunkPlanning<Job.Plan>
        do {
            planning = try await readers.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }.value
        } catch {
            return .storeFailed(error)
        }
        guard case .chunk(let plan) = planning else {
            return .drained
        }
        let output: Job.Output
        do {
            output = try await job.compute(plan)
        } catch {
            return .computeFailed(error)
        }
        let outcome: JobOutcome
        do {
            outcome = try await commit(output, writer: writer, context: context)
        } catch {
            return .storeFailed(error)
        }
        job.committed(output)
        switch outcome {
        case .progressed(let processed): return .progressed(processed)
        case .discardedStale: return .stale
        case .drained: return .drained
        }
    }

    /// Commits one chunk's output inside a `job.chunk` interval, which measures the 50 ms budget of deferred
    /// job transactions (backbone 9.1); the interval ends whether the transaction commits or fails.
    private func commit(_ output: Job.Output, writer: FencedWriter, context: CommitContext)
        async throws(StoreFailure) -> JobOutcome
    {
        let interval = Signposts.begin(.jobChunk)
        defer { interval.end() }
        return try await writer.write(.job(Job.name, TraceID.random()), context: context) { txn throws(StoreFailure) in
            try job.commit(output, in: &txn)
        }.value
    }
}

/// Why a job could not be registered.
package enum JobRegistrationError: Error, Sendable, Equatable {
    /// Another job already uses this name.
    case duplicateJob(JobName)
}
