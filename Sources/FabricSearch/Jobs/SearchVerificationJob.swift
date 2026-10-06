internal import FabricCore
package import FabricStore
package import FabricWork
internal import os

/// The `searchVerification` job (DC 14.8, 5.5: `appOnly`, app idle for 5 minutes, weekly, priority 6), and the
/// executor of every rebuild request.
///
/// FTS5's `integrity-check` cannot run on a `query_only` reader and holds the write lock for about a second per
/// 400,000 rows (attack X3), so it is never a job chunk. Instead a run samples 1,000 random documents on a
/// reader, `samplesPerChunk` per chunk: each sample's sealed text is re-tokenised and a MATCH on two of its blind
/// tokens (its room token and one text token) must return the document. A failed sample, a search statement
/// failing with `SQLITE_CORRUPT_VTAB` (D15), or a rebuild request (`requestRebuild`, which the query engine's
/// damage sink, the writer's projection and the `searchIndex` job call on that failure) makes the chunk's commit run `SearchRebuild.rebuildAll`; the `searchIndex` job then
/// re-indexes from the event store with no network (C95).
///
/// The runtime schedules a run with `scheduleRun` when its idle trigger fires; nothing here reads a clock.
///
/// ```swift
/// try await writer.write(.job(SearchVerificationJob.name, trace), context: context) { txn in
///     try SearchVerificationJob.scheduleRun(in: &txn)
/// }
/// ```
package struct SearchVerificationJob: DeferredJob {
    /// The chunk's planned step.
    package typealias Plan = VerificationStep
    /// The same step; verification reads only.
    package typealias Output = VerificationStep

    /// `searchVerification`.
    package static let name = JobName("searchVerification")
    /// The app only.
    package static let drainPolicy = DrainPolicy.appOnly
    /// Level 6.
    package static let priority = JobPriority.idle
    /// Documents sampled per run.
    package static let samplesPerRun = 1_000
    /// Documents sampled per chunk (about 50 ms on a reader).
    static let samplesPerChunk = 100

    /// The source of sample positions.
    private let sampler: any VerificationSampler

    /// The job, sampling with `sampler` (the system random source in production).
    package init(sampler: any VerificationSampler = SystemVerificationSampler()) {
        self.sampler = sampler
    }

    /// Starts a verification run of `samplesPerRun` samples, unless a run or a rebuild is waiting already.
    package static func scheduleRun(in txn: inout WriteTransaction) throws(StoreFailure) {
        guard try JobMarks.next(job: name, limit: 1, in: txn).isEmpty else {
            return
        }
        try JobMarks.add(job: name, item: VerificationMark.sample(remaining: Int64(samplesPerRun)).item, priority: MarkPriority(1), in: &txn)
    }

    /// Requests a full rebuild (FTS5 damage seen by a query, by the writer's projection or by the `searchIndex`
    /// job), which the next chunk runs.
    package static func requestRebuild(in txn: inout WriteTransaction) throws(StoreFailure) {
        try JobMarks.add(job: name, item: VerificationMark.rebuild.item, priority: MarkPriority(0), in: &txn)
    }

    /// Whether a rebuild request waits for the next chunk. The `searchIndex` job yields to it: writing into a
    /// damaged FTS5 table fails, and the rebuild queues every event for that job again anyway.
    package static func rebuildRequested(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        let next = try JobMarks.next(job: name, limit: 1, in: snapshot).first
        return next.flatMap { VerificationMark(item: $0.item) } == .rebuild
    }

    /// The next step: a requested rebuild, else one chunk of samples verified on this snapshot.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<VerificationStep> {
        guard let mark = try JobMarks.next(job: Self.name, limit: 1, in: snapshot).first else {
            return .drained
        }
        switch VerificationMark(item: mark.item) {
        case .rebuild?:
            return .chunk(VerificationStep(mark: mark.item, verdict: .rebuild))
        case .sample(let remaining)?:
            let count = Int(min(remaining, Int64(Self.samplesPerChunk)))
            let verdict: VerificationVerdict
            do throws(StoreFailure) {
                let passed = try IndexSampling(sampler: sampler).verify(count: count, in: snapshot)
                verdict = passed ? .passed(remaining: remaining - Int64(count)) : .rebuild
            } catch {
                guard case .corruptProjection(let projection) = error, projection == .searchIndex else {
                    throw error
                }
                verdict = .rebuild
            }
            return .chunk(VerificationStep(mark: mark.item, verdict: verdict))
        case nil:
            return .chunk(VerificationStep(mark: mark.item, verdict: .passed(remaining: 0)))
        }
    }

    /// Nothing to do off the writer: sampling happened on the snapshot.
    package func compute(_ plan: VerificationStep) async throws(JobFailure) -> VerificationStep {
        plan
    }

    /// Removes the mark, then rebuilds the index or leaves the rest of the run.
    package func commit(_ output: VerificationStep, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        try JobMarks.remove(job: Self.name, item: output.mark, in: &txn)
        switch output.verdict {
        case .rebuild:
            for mark in try JobMarks.next(job: Self.name, limit: 16, in: txn) {
                try JobMarks.remove(job: Self.name, item: mark.item, in: &txn)
            }
            Log.search.error("search index damaged or rebuild requested; rebuilding from the event store")
            try SearchRebuild.rebuildAll(in: &txn)
        case .passed(let remaining) where remaining > 0:
            try JobMarks.add(
                job: Self.name, item: VerificationMark.sample(remaining: remaining).item, priority: MarkPriority(1), in: &txn)
        case .passed:
            break
        }
        return .progressed(processed: 1)
    }
}

/// One chunk of the verification job.
package struct VerificationStep: Sendable {
    /// The mark the chunk works on, as stored.
    let mark: [UInt8]
    /// What the chunk found.
    let verdict: VerificationVerdict
}

/// What a verification chunk found.
enum VerificationVerdict: Sendable, Equatable {
    /// Every sample matched; this many samples of the run remain.
    case passed(remaining: Int64)
    /// A sample failed, FTS5 reported damage, or a rebuild was requested.
    case rebuild
}

/// The marks of the verification job.
enum VerificationMark: Sendable, Equatable {
    /// A run with this many samples left.
    case sample(remaining: Int64)
    /// A full rebuild was requested.
    case rebuild

    /// The mark of stored bytes; nil for bytes this build does not write.
    init?(item: [UInt8]) {
        switch (item.first, MarkBytes.integers(Array(item.dropFirst()))) {
        case (1, let numbers) where numbers.count == 1: self = .sample(remaining: numbers[0])
        case (2, let numbers) where numbers.isEmpty: self = .rebuild
        default: return nil
        }
    }

    /// The stored bytes.
    var item: [UInt8] {
        switch self {
        case .sample(let remaining): [1] + MarkBytes.bytes([remaining])
        case .rebuild: [2]
        }
    }
}

/// Picks sample positions in the document key range.
package protocol VerificationSampler: Sendable {
    /// A value in `range`.
    func position(in range: ClosedRange<Int64>) -> Int64
}

/// The system random source.
package struct SystemVerificationSampler: VerificationSampler {
    /// The sampler.
    package init() {}

    /// A uniformly random value in `range`.
    package func position(in range: ClosedRange<Int64>) -> Int64 {
        Int64.random(in: range)
    }
}
