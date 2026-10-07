package import FabricCore
package import FabricStore
internal import os

/// The durable intent engine of one owned account (backbone 4.4, DC 5.2 to 5.4).
///
/// Constructible only with the account's `FencedWriter`, so executing intents is an owner capability (backbone
/// 3.4). `run()` loads every live intent and schedules it: a serial lane runs strictly one intent at a time in
/// lane order, and a parked or failed head blocks only its own lane (C54); a dependent runs once its
/// dependencies allow; remote steps respect the per-class limits of DC 5.2 and wait for a satisfied path. The
/// loop re-evaluates after commits, step outcomes, retry timers and condition changes, reading one snapshot for
/// every event that arrived while it was busy (`EngineMailbox`), and a cancelled loop returns after the snapshot
/// in hand without starting anything, so a yielding owner is not held by a queue of events (backbone 3.3,
/// 9.1). Retry instants live in memory and are recomputed from the new process's clock after a restart or
/// handover, with attempts reset (at most once per 60 s per intent, backbone 4.6).
///
/// Rows whose kind, step or payload version this build does not know are never run or written; their lane
/// and their dependents wait in this build only (attack R3-INTEGRITY-10).
///
/// ```swift
/// let engine = IntentEngine(writer: writer, readers: readers, feed: feed, kinds: kinds, conditions: conditions)
/// try await engine.run()
/// ```
package actor IntentEngine {
    /// The fenced writer, proof of ownership.
    let writer: FencedWriter
    /// Snapshots for scheduling, remote steps and observation checks.
    let readers: ReaderPool
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// The context of the engine's transactions.
    let context: WriteContextSource
    /// The in-process change feed.
    let feed: ChangeFeed
    /// Path, credential and wake conditions.
    let conditions: any WorkConditions
    /// The continuous clock of delays and deadlines.
    let clock: EngineClock
    /// Backoff jitter.
    let jitter: JitterSource
    /// Concurrency limits of remote steps.
    let limits: RemoteStepLimits
    /// Runs plans in child tasks.
    let runner: StepRunner
    /// Whether the loop runs.
    var runState: EngineRun = .notStarted
    /// Per-intent activity of live intents.
    var tracking: [IntentID: IntentTracking] = [:]
    /// The network path as last reported.
    var path: PathStatus
    /// The credential generation as last reported.
    var credentials: CredentialEpoch
    /// The live rows of the last snapshot.
    var lastLive: [IntentHeader] = []
    /// Intents this process has seen live.
    var seen: Set<IntentID> = []
    /// Changes since the last reconcile, matched against observation watches.
    var pendingChanges = DirtySet()
    /// Intents with an observation check in flight.
    var checking: Set<IntentID> = []
    /// Intents a control operation is writing; their handles are resolved by that operation.
    var controlled: Set<IntentID> = []
    /// Handles waiting for intents to settle.
    var waiters: [IntentID: [CheckedContinuation<IntentOutcome, Never>]] = [:]
    /// The last timer token handed out.
    var lastToken: UInt64 = 0
    /// What the loop has done so far (tests and diagnostics).
    package internal(set) var statistics = EngineLoopStatistics()

    /// An engine for one owned account.
    package init(
        writer: FencedWriter, readers: ReaderPool, feed: ChangeFeed, kinds: IntentKindRegistry,
        conditions: any WorkConditions, time: TimeSource = .system, jitter: JitterSource = .random,
        context: WriteContextSource = .withoutAttention, limits: RemoteStepLimits = .standard
    ) {
        self.writer = writer
        self.readers = readers
        self.feed = feed
        self.kinds = kinds
        self.conditions = conditions
        self.jitter = jitter
        self.context = context
        self.limits = limits
        clock = EngineClock(time.continuous)
        runner = StepRunner(
            writer: writer, readers: readers, kinds: kinds, conditions: conditions, jitter: jitter, context: context)
        path = conditions.current().path
        credentials = conditions.current().credentials
    }

    /// Runs until the task is cancelled or ownership is lost; open handles then resolve `engineStopped`. An
    /// engine runs once: its writer's lease ends with it, and the next owner builds a new engine.
    package func run() async throws(WorkStop) {
        guard case .notStarted = runState else {
            return
        }
        let mailbox = EngineMailbox()
        runState = .running(mailbox)
        let subscription = feed.subscribeToEveryCommit()
        let conditionEvents = conditions.events()
        let exit = await withDiscardingTaskGroup(returning: EngineExit.self) { group in
            group.addTask {
                for await _ in subscription.wakeups {
                    mailbox.signal()
                }
            }
            group.addTask {
                for await event in conditionEvents {
                    mailbox.post(.condition(event))
                }
            }
            let exit = await loop(mailbox, commits: subscription, group: &group)
            group.cancelAll()
            return exit
        }
        runState = .stopped
        mailbox.close()
        let open = waiters
        waiters = [:]
        open.values.joined().forEach { $0.resume(returning: .engineStopped) }
        if case .ownershipLost = exit {
            Log.intents.notice("intent engine stopped: ownership lost")
            throw .ownershipLost
        }
    }

    /// A handle that resolves when the intent settles.
    package nonisolated func handle(for id: IntentID) -> IntentHandle {
        IntentHandle(id: id, engine: self)
    }

    /// Asks the loop to look at the store again (after a control operation wrote outside the loop).
    func poke() {
        if case .running(let mailbox) = runState {
            mailbox.post(.poke)
        }
    }

    /// Marks an intent as being written by a control operation, so a snapshot that no longer shows it does not
    /// resolve its handles before the operation does.
    func beginControl(of id: IntentID) {
        controlled.insert(id)
    }

    /// Ends a control operation and wakes the loop.
    func endControl(of id: IntentID) {
        controlled.remove(id)
        poke()
    }

    /// Resolves the handles of an intent a control operation cancelled.
    func resolveCancelled(_ id: IntentID) {
        settle(id, .cancelled)
    }

    /// Waits for an intent to settle (`IntentHandle.outcome()`).
    func awaitOutcome(of id: IntentID) async -> IntentOutcome {
        if case .stopped = runState {
            return .engineStopped
        }
        return await withCheckedContinuation { continuation in
            waiters[id, default: []].append(continuation)
            poke()
        }
    }

    /// The loop: an initial attempt reset (acquisition), then one reconcile after every wakeup that brought news,
    /// absorbing every event and commit that arrived since the last one first. Cancellation ends it before the
    /// next batch, so the events still queued are dropped with the engine, which keeps nothing in memory that the
    /// next owner needs (backbone 4.4).
    func loop(_ mailbox: EngineMailbox, commits: ChangeSubscription, group: inout DiscardingTaskGroup) async
        -> EngineExit
    {
        guard case .proceed = await resetAttempts(.acquisition) else {
            return .ownershipLost
        }
        await reconcile(mailbox: mailbox, group: &group)
        for await _ in mailbox.wakeups {
            guard !Task.isCancelled else {
                break
            }
            let records = commits.drain()
            let events = records.isEmpty ? mailbox.take() : [.storeChanged(records)] + mailbox.take()
            guard !events.isEmpty else {
                continue
            }
            statistics.absorbed(batchOf: events.count)
            for event in events {
                guard case .proceed = await absorb(event, mailbox: mailbox, group: &group) else {
                    return .ownershipLost
                }
            }
            guard !Task.isCancelled else {
                break
            }
            await reconcile(mailbox: mailbox, group: &group)
        }
        return .cancelled
    }

    /// Updates the in-memory state for one event; `.ownershipLost` ends the loop.
    func absorb(_ event: EngineEvent, mailbox: EngineMailbox, group: inout DiscardingTaskGroup) async
        -> LoopProgress
    {
        switch event {
        case .storeChanged(let records):
            records.forEach { pendingChanges.formUnion($0.changes) }
        case .stepFinished(let id, let completion):
            return finished(id, completion, mailbox: mailbox, group: &group)
        case .observationChecked(let id, let completion):
            checking.remove(id)
            switch completion {
            case .ownershipLost: return .ownershipLost
            case .settled(let outcome): settle(id, outcome)
            case .advanced, .awaitingObservation, .retry, .localRetry, .waitForPath, .waitForCredentials, .notObserved,
                .superseded:
                break
            }
        case .timerFired(let id, let token):
            switch tracking[id]?.activity {
            case .retrying(token, let action): tracking[id]?.activity = .due(action)
            case .observing(token): tracking[id]?.activity = .due(.readBackObservation)
            default: break
            }
        case .condition(.path(let status)):
            let recovered = path == .unsatisfied && status == .satisfied
            path = status
            if case .satisfied = status {
                makeDue { activity in
                    guard case .waitingForPath(let action) = activity else { return nil }
                    return action
                }
            }
            if recovered {
                return await resetAttempts(.recovery)
            }
        case .condition(.credentials(let epoch)):
            credentials = epoch
            makeDue { activity in
                guard case .waitingForCredentials(let observed, let action) = activity, observed != epoch else { return nil }
                return action
            }
        case .condition(.wake):
            return await resetAttempts(.recovery)
        case .poke:
            break
        }
        return .proceed
    }

    /// Applies a plan's completion; `.ownershipLost` ends the loop.
    func finished(
        _ id: IntentID, _ completion: StepCompletion, mailbox: EngineMailbox, group: inout DiscardingTaskGroup
    ) -> LoopProgress {
        tracking[id]?.origin = completion.remoteOrigin
        switch completion {
        case .advanced, .awaitingObservation:
            tracking[id]?.activity = .due(.runStep)
            tracking[id]?.localAttempt = .first
        case .retry(let delay, let action):
            startTimer(id, after: delay, then: action, mailbox: mailbox, group: &group)
        case .localRetry(let delay):
            let next = (tracking[id]?.localAttempt ?? .first).next
            tracking[id]?.localAttempt = next
            startTimer(id, after: delay, then: .runStep, mailbox: mailbox, group: &group)
        case .waitForPath(let action):
            tracking[id]?.activity = path == .satisfied ? .due(action) : .waitingForPath(then: action)
        case .waitForCredentials(let epoch, let action):
            tracking[id]?.activity =
                credentials == epoch ? .waitingForCredentials(after: epoch, then: action) : .due(action)
        case .settled(let outcome):
            settle(id, outcome)
        case .notObserved, .superseded:
            tracking[id]?.activity = .due(.runStep)
        case .ownershipLost:
            return .ownershipLost
        }
        return .proceed
    }

    /// Resolves the handles of a settled intent and forgets it; a parked intent stays tracked, and whatever
    /// request its step issued before the park counts as possibly delivered when the user reopens it.
    func settle(_ id: IntentID, _ outcome: IntentOutcome) {
        switch outcome {
        case .succeeded, .failed, .cancelled, .removed, .engineStopped:
            tracking[id] = nil
        case .parked:
            tracking[id]?.activity = .due(.runStep)
            tracking[id]?.origin = .possiblyAttempted
        }
        waiters.removeValue(forKey: id)?.forEach { $0.resume(returning: outcome) }
    }

    /// Makes every intent whose activity `transform` maps to an action due for that action.
    func makeDue(_ transform: (IntentActivity) -> RetryAction?) {
        for (id, entry) in tracking {
            if let action = transform(entry.activity) {
                tracking[id]?.activity = .due(action)
            }
        }
    }
}
