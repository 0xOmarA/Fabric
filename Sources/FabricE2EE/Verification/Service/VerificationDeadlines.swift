package import FabricCore
package import FabricStore
internal import os

/// The owner's lease-scoped timer that commits the deadlines of verification flows (EI 1.24,
/// R2-NOTIFICATIONS-13): a flow that makes no progress ends `done(.timedOut)` (or `verifiedWithoutSecrets`
/// while it waits for secrets) when its `expiresAt` passes, even when no verification traffic arrives.
///
/// Deadlines are persisted on the homeserver clock (`verification_flow.expires_at`), so the timer holds nothing
/// a handover could lose. Each pass reads the homeserver's time, applies `VerificationService.expireDue` in one
/// `.job` transaction when a flow is due, and sleeps on the continuous clock until the next deadline after now.
/// It wakes early on every commit that marks `trust` (every flow write does, so a new or progressed flow re-arms
/// it) and, while the homeserver's time is still unknown at the start of a lease, on the first commit after a
/// response carried a `Date`: a new owner therefore checks `expiresAt` against its first response and commits
/// an expired flow's timeout at once. A flow whose deadline passed while its phase waits for something else (a
/// signature read-back) is re-examined at its next phase change.
///
/// The account runtime (W9.1, `AccountRuntime`'s owner components) creates one per owned account with the
/// owner's writer, readers and change feed, the verification service, and the continuous clock its homeserver
/// clock measures elapsed time on, runs `run()` for the lease and cancels it when the lease ends.
///
/// Right before each park the timer tells its `DeadlineObservation` what it parks for (`DeadlinePark`): the account
/// runtime observes nothing, and a test on the manual clock reads after `settle()` whether the timer waits for the
/// homeserver's time, for any flow change, or until a deadline, so it acts at a known point of the loop instead of
/// racing it.
///
/// ```swift
/// let deadlines = VerificationDeadlines(service: service, writer: writer, readers: readers, feed: feed, time: time)
/// group.addTask { try await deadlines.run() }   // cancelled with the lease
/// ```
package actor VerificationDeadlines {
    /// The origin of the timer's transactions.
    package static let job = JobName("e2ee.verificationDeadlines")

    /// The flows.
    private let service: VerificationService
    /// The owner's writer.
    private let writer: FencedWriter
    /// The owner's readers.
    private let readers: ReaderPool
    /// The writer's change feed.
    private let feed: ChangeFeed
    /// The continuous clock the homeserver clock measures elapsed time on; the timer sleeps on it.
    private let clock: OpenedClock
    /// The same clock read as `ContinuousClock` instants: the `now` of the timer's transactions (backbone 3.7).
    private let instants: ContinuousReading
    /// The activity the timer's tasks are counted in.
    private let activity: Activity
    /// Wakes the loop when a flow or the homeserver's time may have changed (a tracked wait).
    private let signal = WakeSignal()
    /// Whether the last pass knew the homeserver's time.
    private var homeserverTime = HomeserverTimeState.unknown
    /// Who is told where the timer parks.
    private let observation: DeadlineObservation

    /// A timer over `service`'s flows, committing through `writer`, reading through `readers`, woken by `feed`
    /// and sleeping on `time.continuous`, that tells nobody where it parks (the account runtime's).
    package init(service: VerificationService, writer: FencedWriter, readers: ReaderPool, feed: ChangeFeed, time: TimeSource) {
        self.init(service: service, writer: writer, readers: readers, feed: feed, time: time, observation: .unobserved)
    }

    /// A timer as `init(service:writer:readers:feed:time:)` builds it that tells `observation` where it parks before
    /// each park (tests).
    package init(
        service: VerificationService, writer: FencedWriter, readers: ReaderPool, feed: ChangeFeed, time: TimeSource,
        observation: DeadlineObservation
    ) {
        self.service = service
        self.writer = writer
        self.readers = readers
        self.feed = feed
        clock = .continuous(of: time)
        instants = ContinuousReading(time.continuous)
        activity = time.activity
        self.observation = observation
    }

    /// Runs until the calling task is cancelled (the lease ends); throws when the store fails, `fenced` included,
    /// so the runtime treats it like its other owner loops.
    package func run() async throws(StoreFailure) {
        let subscription = feed.subscribeToEveryCommit()
        let end = await withTrackedTaskGroup(in: activity, of: DeadlinesEnd.self) { group in
            group.addTask("verificationDeadlines.commits") {
                for await _ in subscription.wakeups {
                    await self.commitsArrived(subscription.drain())
                }
                return .stopped
            }
            group.addTask("verificationDeadlines.loop") {
                await self.loop()
            }
            let first = await group.next() ?? .stopped
            group.cancelAll()
            return first
        }
        if case .failed(let failure) = end {
            throw failure
        }
    }

    /// Wakes the loop when a commit marked `trust` or the homeserver's time became known since the last pass.
    private func commitsArrived(_ records: [CommitRecord]) {
        let flowsMayHaveChanged = records.contains { $0.changes.kinds.contains(.trust) }
        let timeBecameKnown: Bool =
            switch (homeserverTime, service.clock.now()) {
            case (.unknown, .known): true
            case (.unknown, .confirmedAbsent), (.unknown, .unknown), (.unknown, .unavailable), (.known, _): false
            }
        if flowsMayHaveChanged || timeBecameKnown {
            signal.notify()
        }
    }

    /// Passes and waits until cancelled or the store fails.
    private func loop() async -> DeadlinesEnd {
        while !Task.isCancelled {
            let generation = signal.generation
            let wait: DeadlineWait
            do {
                wait = try await pass()
            } catch {
                Log.verification.error("verification deadlines stopped: \(String(describing: error), privacy: .public)")
                return .failed(error)
            }
            await self.wait(wait, since: generation)
        }
        return .stopped
    }

    /// Commits the deadline of every flow due now and returns what to wait for next.
    private func pass() async throws(StoreFailure) -> DeadlineWait {
        guard case .known(let now) = service.clock.now() else {
            homeserverTime = .unknown
            return .homeserverTime
        }
        homeserverTime = .known
        let plan = try await readers.read { snapshot throws(StoreFailure) in
            DeadlinePlan(
                anyDue: !(try VerificationFlowStore.due(at: now, in: snapshot)).isEmpty,
                next: try VerificationFlowStore.nextDeadline(after: now, in: snapshot))
        }.value
        if plan.anyDue {
            let service = self.service
            let instant = instants.now
            _ = try await writer.write(.job(Self.job, TraceID.random()), context: CommitContext(attention: .none, now: instant, receivedAt: instant)) {
                txn throws(StoreFailure) in try service.expireDue(now: now, in: &txn)
            }
        }
        return plan.next.map(DeadlineWait.until) ?? .flowChange
    }

    /// Waits for a change after `generation` and, for a deadline, at most until the homeserver clock reaches it. The
    /// continuous reading is taken before the homeserver's time, so time that passes between the two reads, or before
    /// the wait starts, only makes the wake earlier, never later; an unknown homeserver time ends the wait at once.
    private func wait(_ wait: DeadlineWait, since generation: Int) async {
        switch wait {
        case .homeserverTime:
            observation.report(.homeserverTimeUnknown)
            await signal.wait(since: generation)
        case .flowChange:
            observation.report(.noDeadline)
            await signal.wait(since: generation)
        case .until(let deadline):
            let start = clock.now
            guard case .known(let now) = service.clock.now() else {
                return
            }
            observation.report(.until(deadline))
            _ = await clock.wait(until: start.advanced(by: now.duration(to: deadline)), or: signal, since: generation)
        }
    }
}

/// What the timer waits for after a pass.
private enum DeadlineWait: Sendable {
    /// The homeserver's time is unknown: a flow change or the time becoming known.
    case homeserverTime
    /// No open flow has a deadline after now: a flow change.
    case flowChange
    /// A flow change, or the homeserver clock reaching this deadline.
    case until(ServerInstant)
}

/// What the owner's deadline timer parks for after a pass, as it tells its observer right before it parks.
package enum DeadlinePark: Sendable, Equatable {
    /// No response has carried the homeserver's time yet: it waits for a flow change or for the time to become known.
    case homeserverTimeUnknown
    /// No open flow has a deadline after now: it waits for a flow change.
    case noDeadline
    /// It waits for a flow change, or for the homeserver clock to reach this deadline, the earliest after now.
    case until(ServerInstant)
}

/// Told where the owner's deadline timer parks, right before each park, so a test acts at a known point of its loop.
package protocol DeadlinesObserver: Sendable {
    /// The timer is about to park for `park`; called on the timer's task, so it must not block.
    func timerParks(_ park: DeadlinePark)
}

/// Whether anybody is told where the deadline timer parks.
package enum DeadlineObservation: Sendable {
    /// Nobody: the account runtime's timer.
    case unobserved
    /// This observer, before each park.
    case observed(any DeadlinesObserver)

    /// Tells the observer, if there is one, that the timer parks for `park`.
    func report(_ park: DeadlinePark) {
        switch self {
        case .unobserved: break
        case .observed(let observer): observer.timerParks(park)
        }
    }
}

/// What one pass read from a snapshot.
private struct DeadlinePlan: Sendable {
    /// Whether a flow is due now.
    let anyDue: Bool
    /// The next deadline after now.
    let next: ServerInstant?
}

/// Whether the last pass knew the homeserver's time.
private enum HomeserverTimeState: Sendable {
    /// No response has carried a `Date` yet.
    case unknown
    /// It was known.
    case known
}

/// How the timer's tasks ended.
private enum DeadlinesEnd: Sendable {
    /// Cancelled with the lease, or the feed ended.
    case stopped
    /// The store failed.
    case failed(StoreFailure)
}
