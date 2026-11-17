package import FabricCore
package import FabricStore
internal import os

/// Drains the deferred jobs one owner may run, one chunk at a time, most urgent job first (DC 5.5).
///
/// Only jobs whose `DrainPolicy` admits the drain's role run (`appOnly` jobs never run in the agent, so it stays
/// light, backbone 10.3). After every committed chunk the drain starts again from the most urgent job, so a
/// job with work never waits behind a less urgent one. A chunk whose work fails is retried under the
/// `maintenance` profile's backoff (backbone 4.6), up to an hour; a recovery the runtime requests (`recoveries`: the
/// network path returned or changed, the Mac woke) ends every job's backoff at the next drain, at most once a minute
/// (`RecoveryResets`), so each job is tried once at once and a failure after that waits the first step again. A fenced
/// writer ends the drain.
///
/// The run loop's waits (its wakeups, a backoff) are tracked waits of `time`'s activity and its children are tracked
/// tasks (backbone 3.7), so a test on a manual clock advances exactly a backoff to see the retried chunk.
///
/// ```swift
/// let drain = JobDrain(writer: writer, readers: readers, jobs: jobs, role: .agent, time: time)
/// try await drain.run(wakeups: marksAdded)
/// ```
package actor JobDrain {
    /// The fenced writer, proof of ownership.
    private let writer: FencedWriter
    /// Snapshots for `prepareChunk`.
    private let readers: ReaderPool
    /// The registered jobs.
    private let jobs: DeferredJobRegistry
    /// The role this drain runs in.
    private let role: DrainRole
    /// The clocks of backoff delays and of the context, and the activity of the run loop.
    private let time: TimeSource
    /// The continuous clock of backoff delays.
    private let clock: OpenedClock
    /// Backoff jitter.
    private let jitter: JitterSource
    /// The context of chunk transactions.
    private let context: WriteContextSource
    /// Jobs waiting out a backoff after a failed chunk.
    private var backoffs: [JobName: JobBackoff] = [:]
    /// The runtime's recovery requests; the caller wakes the drain after each.
    private let recoveries: RecoveryRequests
    /// How many of them the drain has taken.
    private var recoveriesSeen: Int
    /// The recoveries that ended the backoffs, at most one a minute.
    private var resets = RecoveryResets()

    /// A drain for one owned account, whose backoffs end at the recoveries of `recoveries` (none unless the owner passes
    /// its own).
    package init(
        writer: FencedWriter, readers: ReaderPool, jobs: DeferredJobRegistry, role: DrainRole,
        time: TimeSource, jitter: JitterSource = .random, context: WriteContextSource = .withoutAttention,
        recoveries: RecoveryRequests = RecoveryRequests()
    ) {
        self.recoveries = recoveries
        recoveriesSeen = recoveries.current
        self.writer = writer
        self.readers = readers
        self.jobs = jobs
        self.role = role
        self.time = time
        clock = .continuous(of: time)
        self.jitter = jitter
        self.context = context
    }

    /// Runs chunks until every eligible job is drained, waiting out a backoff, or repeatedly stale, or until the task
    /// is cancelled: a cancelled drain finishes the chunk in hand (its transaction commits or rolls back whole) and
    /// starts no other, so a yielding owner's teardown never waits for the rest of the backlog (backbone 3.3, 9.1);
    /// the marks stay for the next owner.
    package func drainAvailable() async throws(WorkStop) -> DrainReport {
        takeRecoveries()
        var report = DrainReport()
        var settled: Set<JobName> = []
        var staleRuns: [JobName: Int] = [:]
        while !Task.isCancelled,
            let job = jobs.eligible(for: role).first(where: { !settled.contains($0.name) && !isBackingOff($0.name) })
        {
            switch await job.runChunk(readers: readers, writer: writer, context: context.context(on: time)) {
            case .drained:
                settled.insert(job.name)
            case .progressed:
                report.chunks.append(job.name)
                backoffs[job.name] = nil
            case .stale:
                report.staleChunks.append(job.name)
                staleRuns[job.name, default: 0] += 1
                if staleRuns[job.name, default: 0] >= Self.staleLimit {
                    settled.insert(job.name)
                }
            case .computeFailed(.classified(let failure)):
                startBackoff(job.name, after: failure)
                settled.insert(job.name)
            case .storeFailed(.fenced):
                throw .ownershipLost
            case .storeFailed(let failure):
                startBackoff(job.name, after: failure.failureClass(under: .salvageReadOnly))
                settled.insert(job.name)
            }
        }
        return report
    }

    /// Drains on every wakeup (marks added, acquisition) and when a backoff ends, until the task is cancelled
    /// or ownership is lost. `wakeups` is the caller's stream; a tracked one keeps the forwarding child's wait tracked.
    package func run<Wakeups: AsyncSequence<Void, Never> & Sendable>(wakeups: Wakeups) async throws(WorkStop) {
        let pair = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let events = pair.stream
        let sink = pair.continuation
        let clock = clock
        let exit = await withTrackedDiscardingTaskGroup(in: time.activity, returning: DrainExit.self) { group in
            group.addTask("work.drain.wakeups") {
                for await _ in wakeups {
                    sink.yield(())
                }
            }
            sink.yield(())
            for await _ in events {
                do {
                    _ = try await drainAvailable()
                } catch {
                    group.cancelAll()
                    return .ownershipLost
                }
                if let wait = nextBackoffEnd() {
                    group.addTask("work.drain.backoff") {
                        do {
                            try await clock.sleep(for: wait)
                        } catch {
                            return
                        }
                        sink.yield(())
                    }
                }
            }
            group.cancelAll()
            return .cancelled
        }
        sink.finish()
        switch exit {
        case .ownershipLost: throw .ownershipLost
        case .cancelled: return
        }
    }

    /// Consecutive stale chunks after which a job waits for the next wakeup.
    private static let staleLimit = 3

    /// Ends every backoff when a recovery arrived since the last drain and the drain admits it (`RecoveryResets`).
    private func takeRecoveries() {
        let requested = recoveries.current
        guard requested != recoveriesSeen else {
            return
        }
        recoveriesSeen = requested
        if resets.admit(at: clock.elapsed()) {
            backoffs.removeAll()
        }
    }

    /// Whether a job is waiting out a backoff now.
    private func isBackingOff(_ name: JobName) -> Bool {
        backoffs[name].map { $0.until > clock.elapsed() } ?? false
    }

    /// Starts or extends a job's backoff after a failure.
    private func startBackoff(_ name: JobName, after failure: FailureClass) {
        let attempt = backoffs[name].map(\.attempt.next) ?? .first
        let delay = RetryPolicy.backoff(profile: .maintenance, attempt: attempt, jitter: jitter.next())
        backoffs[name] = JobBackoff(attempt: attempt, until: clock.elapsed() + delay)
        Log.migration.error(
            "deferred job \(name.rawValue, privacy: .public) failed (\(failure.name.rawValue, privacy: .public)); retrying later")
    }

    /// The time until the earliest backoff ends, if any job is backing off.
    private func nextBackoffEnd() -> Duration? {
        let now = clock.elapsed()
        return backoffs.values.map(\.until).filter { $0 > now }.min().map { $0 - now }
    }
}

/// What a drain did.
package struct DrainReport: Sendable, Equatable {
    /// The jobs of the committed chunks, in commit order.
    package fileprivate(set) var chunks: [JobName] = []
    /// The jobs of chunks discarded as stale.
    package fileprivate(set) var staleChunks: [JobName] = []
}

/// A job waiting after a failed chunk.
private struct JobBackoff: Sendable {
    /// The failed attempt.
    let attempt: RetryAttempt
    /// When it may run again, on the drain's clock.
    let until: Duration
}

/// Why the drain loop ended.
private enum DrainExit: Sendable {
    /// The writer was fenced.
    case ownershipLost
    /// The task was cancelled.
    case cancelled
}
