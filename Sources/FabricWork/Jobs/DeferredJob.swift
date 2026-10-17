package import FabricCore
package import FabricStore

/// Durable, chunked background work that drains work marks (backbone 4.1, DC 5.5): re-decryption after a
/// backup import, search back-fill, data migrations, pruning, compaction.
///
/// A chunk reads its inputs from a snapshot (`prepareChunk`), does its off-transaction work (`compute`), and
/// applies the result in one fenced transaction under the 50 ms budget (`commit`), checking staleness first:
/// inputs that changed since `prepareChunk` (a room epoch, a content version) make the commit write nothing and
/// return `discardedStale` (backbone 6.3). State a job holds outside the store (an open file, a user's
/// pending request) changes only in `committed`, which runs once the chunk's transaction committed: a body
/// that returned can still be rolled back by the writer (fence loss, projections, I/O), and state changed in
/// the body would then describe writes that never happened (CR-W8-9).
///
/// ```swift
/// struct RecountJob: DeferredJob {
///     static let name = JobName("recount")
///     static let drainPolicy = DrainPolicy.anyOwner
///     static let priority = JobPriority.high
///     // prepareChunk reads the next marks, compute does nothing, commit recounts and removes the marks
/// }
/// ```
package protocol DeferredJob: Sendable {
    /// The chunk's inputs, read from a snapshot.
    associatedtype Plan: Sendable
    /// The chunk's off-transaction results.
    associatedtype Output: Sendable
    /// Stable name used for marks, logs and `CommitOrigin.job`.
    static var name: JobName { get }
    /// Which owner may drain it.
    static var drainPolicy: DrainPolicy { get }
    /// Scheduling class relative to other jobs.
    static var priority: JobPriority { get }
    /// Reads the next chunk's inputs from a snapshot; no transaction is held while it runs.
    func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<Plan>
    /// Off-transaction work for the chunk (tokenisation, decryption fan-out, network reads); may be empty.
    func compute(_ plan: Plan) async throws(JobFailure) -> Output
    /// Applies the chunk inside one transaction under the 50 ms budget, checking staleness first.
    func commit(_ output: Output, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome
    /// Runs after the transaction in which `commit` applied `output` committed, and never after one that rolled
    /// back, so state outside the store follows only durable writes (CR-W8-9).
    func committed(_ output: Output)
}

extension DeferredJob {
    /// Nothing: most jobs keep all their state in the store, which the transaction itself commits or rolls back.
    package func committed(_ output: Output) {}
}

/// Whether a job has work (DC 5.5).
package enum JobChunkPlanning<Plan: Sendable>: Sendable {
    /// The next chunk to compute and commit.
    case chunk(Plan)
    /// No marks remain.
    case drained
}

/// What one chunk achieved (DC 5.5).
package enum JobOutcome: Sendable, Equatable {
    /// Work applied; more may remain.
    case progressed(processed: Int)
    /// The inputs changed since `prepareChunk` (room epoch, content version); nothing written (backbone 6.3).
    case discardedStale
    /// No marks remain.
    case drained
}

/// Which owner may drain a job (backbone 10.3, DC 5.5).
package enum DrainPolicy: Sendable, Hashable {
    /// Either role: the app or the agent, whichever owns the account (data migrations, recount, compaction).
    case anyOwner
    /// Only the app role, so the agent stays light (bootstrap, search back-fill, the projection audit).
    case appOnly

    /// Whether a drain running in `role` may run the job.
    package func admits(_ role: DrainRole) -> Bool {
        switch (self, role) {
        case (.anyOwner, _), (.appOnly, .app): true
        case (.appOnly, .agent): false
        }
    }
}

/// The role a drain runs in (the host's roles map onto these).
package enum DrainRole: Sendable, Hashable {
    /// The app role.
    case app
    /// The headless agent role.
    case agent
}

/// The scheduling class of a job; a lower level drains first (DC 5.5 table).
package enum JobPriority: Int64, Sendable, Hashable, CaseIterable, Comparable {
    /// Level 1: bootstrap chunks, data migrations.
    case urgent = 1
    /// Level 2: recount, gap prefetch.
    case high = 2
    /// Level 3: search indexing.
    case elevated = 3
    /// Level 4.
    case normal = 4
    /// Level 5: compaction.
    case low = 5
    /// Level 6: search verification, the projection audit.
    case idle = 6

    /// Orders by level.
    package static func < (lhs: JobPriority, rhs: JobPriority) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Why a chunk's off-transaction work failed; retried under the `maintenance` profile (backbone 4.6).
package enum JobFailure: Error, Sendable, Equatable {
    /// A classified failure of the chunk's work.
    case classified(FailureClass)
}
