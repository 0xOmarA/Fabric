package import FabricCore
package import FabricNet
package import FabricStore
internal import FabricWork
internal import os
internal import Synchronization

/// The owner's refresh of the account's server facts as a supervised loop (ES 1.2.5): `ServerFactsJob`'s four
/// idempotent reads when this process becomes the owner, after a wake once the last refresh is 1 hour of awake time
/// old, and in the app every 6 hours of awake time (`ServerFactsSchedule`); the agent keeps no timer (backbone 9.1).
/// In either role, a refresh that left a fact unknown after a failure that may pass (no network yet, a 5xx, a
/// timeout) is followed by another after `ServerFactsSchedule.retryDelay` of awake time, growing from 2 s to 600 s, until
/// one settles every fact: the facts of a server unreachable at launch are never left unknown for hours.
///
/// A refresh merges into the stored facts and, when anything changed, records them in one fenced transaction marking
/// `serverFacts`, so the window's media repository follows the endpoint generation the new `/versions` implies (C92).
/// It runs beside the deferred-job drain rather than as one of its jobs: the drain runs one chunk at a time, and a
/// refresh that waits for a network path would hold every other job behind it, while nothing may ever wait for a
/// refresh (C58, C81).
///
/// ```swift
/// loops.append(supervised { ServerFactsLoop(parts: factsParts) })
/// ```
package struct ServerFactsLoop: SupervisedLoop {
    /// `serverFacts`.
    package static let name = LoopName("serverFacts")
    /// The origin of the transactions that record a refresh.
    package static let job = JobName("edge.serverFacts")

    /// What the loop works with.
    private let parts: ServerFactsLoopParts

    /// A loop over `parts`.
    package init(parts: ServerFactsLoopParts) {
        self.parts = parts
    }

    /// Refreshes at once, then on every due wake, on every due retry and, in the app, every 6 hours of awake time, until
    /// cancelled or the writer is fenced.
    package func run(liveness: LivenessReporter) async throws(LoopExit) {
        let events = parts.conditions.subscribe()
        let awake = OpenedClock.suspending(of: parts.time)
        let moments = RefreshMoments()
        let retries = FactsRetries()
        let firstSettlement: FactsSettlement
        do {
            firstSettlement = try await refresh()
        } catch {
            throw LoopExit(error)
        }
        moments.refreshed(at: awake.elapsed())
        let firstRetry = retries.record(firstSettlement, at: awake.elapsed())
        liveness.progressed()
        let triggers = TrackedStream<FactsTrigger>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let sink = triggers.continuation
        let role = parts.role
        let end = await withTrackedDiscardingTaskGroup(in: parts.time.activity, returning: FactsLoopEnd.self) { group in
            group.addTask("serverFacts.wakes") {
                for await event in events {
                    if case .wake = event {
                        sink.yield(.wake)
                    }
                }
            }
            if case .app = role {
                group.addTask("serverFacts.timer") { await Self.tick(awake: awake, moments: moments, sink: sink) }
            }
            if let firstRetry {
                group.addTask("serverFacts.retry") { await Self.retry(at: firstRetry, awake: awake, sink: sink) }
            }
            for await trigger in triggers.stream {
                let now = awake.elapsed()
                // A retry that came due decides whatever woke the loop, so a wake that replaced the retry's trigger in
                // the one-place buffer never drops it; a retry woken by a plan an earlier refresh replaced is ignored.
                let scheduled: ServerFactsTrigger
                if retries.isDue(at: now) {
                    scheduled = .retryDue
                } else if let other = trigger.scheduled(awakeSinceRefresh: now - moments.last) {
                    scheduled = other
                } else {
                    continue
                }
                guard case .refreshNow = ServerFactsSchedule.decide(scheduled, role: role) else {
                    continue
                }
                let settlement: FactsSettlement
                do throws(StoreFailure) {
                    settlement = try await refresh()
                } catch {
                    group.cancelAll()
                    return .failed(error)
                }
                moments.refreshed(at: awake.elapsed())
                if let due = retries.record(settlement, at: awake.elapsed()) {
                    group.addTask("serverFacts.retry") { await Self.retry(at: due, awake: awake, sink: sink) }
                }
                liveness.progressed()
            }
            group.cancelAll()
            return .cancelled
        }
        sink.finish()
        if case .failed(let failure) = end {
            throw LoopExit(failure)
        }
    }

    /// The app's timer: a periodic trigger once 6 hours of awake time passed since the later of the last refresh and the
    /// last trigger, so a refresh still running when the timer fires never makes it fire again at once.
    private static func tick(awake: OpenedClock, moments: RefreshMoments, sink: TrackedStream<FactsTrigger>.Continuation) async {
        var fired = Duration.zero
        while !Task.isCancelled {
            let reading = max(moments.last, fired) + ServerFactsSchedule.appPeriod
            do {
                try await awake.sleep(until: ClockReading(sinceOrigin: reading))
            } catch {
                return
            }
            fired = reading
            sink.yield(.periodic)
        }
    }

    /// Wakes the loop once the awake clock reads `due`, unless the loop ends first.
    private static func retry(at due: Duration, awake: OpenedClock, sink: TrackedStream<FactsTrigger>.Continuation) async {
        do {
            try await awake.sleep(until: ClockReading(sinceOrigin: due))
        } catch {
            return
        }
        sink.yield(.retry)
    }

    /// One refresh: the stored facts, the four reads merged into them, and the record of a change; answers whether a
    /// fact is still unknown after a passing failure.
    private func refresh() async throws(StoreFailure) -> FactsSettlement {
        let stored = try await storedFacts()
        let update = await parts.facts.refresh(account: parts.account, previous: stored.values, trace: TraceID.random())
        guard case .changed = update.change else {
            return update.settlement
        }
        _ = try await parts.writer.write(.job(Self.job, TraceID.random()), context: parts.context()) { txn throws(StoreFailure) in
            let current = try txn.storeMeta().commitSeq
            let commit: CommitSeq
            do throws(CounterError) {
                commit = try current.next()
            } catch {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the commit counter is exhausted"))
            }
            try ServerFactsRecord.record(update.facts(refreshedAt: commit), in: &txn)
        }
        Log.network.info("server facts recorded for account \(parts.account.rawValue, privacy: .private(mask: .hash))")
        return update.settlement
    }

    /// The stored facts; a document this build cannot read is replaced by the refresh as if nothing had been recorded.
    private func storedFacts() async throws(StoreFailure) -> StoredServerFacts {
        do {
            return try await parts.readers.read { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }.value
        } catch .corruptRow(let location) {
            Log.network.error("stored server facts unreadable (\(cases: location)); refreshing from nothing")
            return .neverRecorded
        }
    }
}

/// What a `ServerFactsLoop` works with.
package struct ServerFactsLoopParts: Sendable {
    /// The account.
    package let account: AccountKey
    /// The four reads and their merge.
    package let facts: ServerFactsJob
    /// The fenced writer.
    package let writer: FencedWriter
    /// The readers.
    package let readers: ReaderPool
    /// The process's role: only the app refreshes on a timer.
    package let role: LaunchRole
    /// The process's path changes and wakes.
    package let conditions: ProcessConditions
    /// The process's clocks: the schedule measures the suspending clock, and the loop's waits are tracked waits of its
    /// activity (backbone 3.7).
    package let time: TimeSource
    /// The context of the recording transactions.
    package let context: @Sendable () -> CommitContext

    /// Parts from their values.
    package init(
        account: AccountKey, facts: ServerFactsJob, writer: FencedWriter, readers: ReaderPool, role: LaunchRole, conditions: ProcessConditions,
        time: TimeSource, context: @escaping @Sendable () -> CommitContext
    ) {
        self.account = account
        self.facts = facts
        self.writer = writer
        self.readers = readers
        self.role = role
        self.conditions = conditions
        self.time = time
        self.context = context
    }
}

/// What asks the loop to consider a refresh after the first one.
private enum FactsTrigger: Sendable {
    /// The Mac woke.
    case wake
    /// The app's timer fired.
    case periodic
    /// A retry's delay passed.
    case retry

    /// The schedule's trigger, with the awake time since the last refresh; none for a retry that is no longer due.
    func scheduled(awakeSinceRefresh since: Duration) -> ServerFactsTrigger? {
        switch self {
        case .wake: .wake(awakeSinceRefresh: since)
        case .periodic: .periodic(awakeSinceRefresh: since)
        case .retry: nil
        }
    }
}

/// The retry plan after refreshes that left a fact unknown: how many in a row did, and when the next is due on the
/// loop's awake clock. Read and written by the loop's own task only; a class so the loop's group closure can hold it.
private final class FactsRetries: Sendable {
    /// The failed refreshes in a row and the reading the next retry is due at.
    private let plan = Mutex<(failed: Int, due: Duration?)>((0, nil))

    /// Records the settlement of a refresh that ended at `moment`; answers when the next retry is due, if one is.
    func record(_ settlement: FactsSettlement, at moment: Duration) -> Duration? {
        plan.withLock { plan in
            switch settlement {
            case .settled:
                plan = (0, nil)
            case .awaitingRetry:
                let failed = min(plan.failed + 1, 30)
                let attempt = (try? RetryAttempt(failed)) ?? .first
                plan = (failed, moment + ServerFactsSchedule.retryDelay(afterFailedRefreshes: attempt))
            }
            return plan.due
        }
    }

    /// Whether a retry is due at `moment`.
    func isDue(at moment: Duration) -> Bool {
        plan.withLock { plan in plan.due.map { moment >= $0 } ?? false }
    }
}

/// When the last refresh finished, on the loop's awake clock, shared by the loop and its timer.
private final class RefreshMoments: Sendable {
    /// The reading of the last refresh.
    private let reading = Mutex(Duration.zero)

    /// The reading of the last refresh.
    var last: Duration {
        reading.withLock { $0 }
    }

    /// Records a refresh that finished at `moment`.
    func refreshed(at moment: Duration) {
        reading.withLock { $0 = moment }
    }
}

/// Why the loop's trigger handling ended.
private enum FactsLoopEnd: Sendable {
    /// The task was cancelled.
    case cancelled
    /// A refresh could not read or record the facts.
    case failed(StoreFailure)
}
