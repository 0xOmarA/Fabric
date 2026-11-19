package import FabricCore
package import FabricStore
internal import os

/// The durable intent engine of one owned account (backbone 4.4, DC 5.2 to 5.4).
///
/// Constructible only with the account's `FencedWriter`, so executing intents is an owner capability (backbone
/// 3.4). `run()` loads every live intent and schedules it: a serial lane runs strictly one intent at a time in
/// lane order, and a parked or failed head blocks only its own lane (C54); a dependent runs once its
/// dependencies allow; remote steps respect the per-class limits of DC 5.2 and wait for a satisfied path. The
/// loop re-evaluates after commits, step outcomes, retry timers and condition changes, and after the backoff of a
/// scheduling snapshot it could not read, reading one snapshot for every event that arrived while it was busy
/// (`EngineMailbox`), and a cancelled loop returns after the snapshot in hand without starting anything, so a
/// yielding owner is not held by a queue of events (backbone 3.3, 9.1). Retry instants live in memory and are
/// recomputed from the new process's clock after a restart or handover, with attempts reset (at most once per 60 s
/// per intent, backbone 4.6).
///
/// Rows whose kind, step or payload version this build does not know are never run or written; their lane
/// and their dependents wait in this build only (attack R3-INTEGRITY-10).
///
/// Every wait of the loop and of its children (the mailbox, commits, conditions, retry and observation timers,
/// handles) is a tracked wait of `time`'s activity, and every child is a tracked task (backbone 3.7). On a manual test
/// clock `runUntilQuiescent()` therefore starts the loop and returns once everything it set in motion has reached a
/// wait: the rows a test then reads are the engine's final word until the next stimulus, with no polling and no real
/// time. `watch(_:)` registers a wait for an intent's outcome before it returns, so a test acts afterwards without a
/// race.
///
/// ```swift
/// let engine = IntentEngine(writer: writer, readers: readers, feed: feed, kinds: kinds, conditions: conditions,
///                           time: time, jitter: .random)
/// try await engine.run()
/// ```
package actor IntentEngine {
    /// The fenced writer, proof of ownership.
    let writer: FencedWriter
    /// The owner's gate of requests on the wire: once a retirement's teardown closed it, no step is started (EI 1.34).
    let wire: WireGate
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
    /// The clocks and the tracked activity of the loop and its children.
    let time: TimeSource
    /// The continuous clock of delays and deadlines.
    let clock: OpenedClock
    /// The clock connectivity bounds are read on (`IntentBound`).
    let wallClock: IntentWallClock
    /// Backoff jitter.
    let jitter: JitterSource
    /// Concurrency limits of remote steps.
    let limits: RemoteStepLimits
    /// Runs plans in child tasks.
    let runner: StepRunner
    /// Where each scheduling snapshot counts while it lives: `work.engineSnapshots` and the rows it holds in
    /// `work.engineSnapshotRows`, beside the waited-for headers a reconcile keeps (backbone 6.4, 9.1).
    let census: ResourceCensus
    /// Whether the loop runs.
    var runState: EngineRun = .notStarted
    /// Per-intent activity of live intents.
    var tracking: [IntentID: IntentTracking] = [:]
    /// The network path as last reported.
    var path: PathStatus
    /// When this engine started, on the bound's clock: a `drop`-bound intent made before it is never sent (`ConnectivityBound`).
    let startedAt: BoundReading
    /// Since when the connection is known to work, on the bound's clock (`ConnectionEvidence`): a `hold`-bound intent whose
    /// hour passed while it worked waited for something else and is not held.
    var connection: ConnectionEvidence
    /// The credential generation as last reported.
    var credentials: CredentialEpoch
    /// Intents this process has seen live.
    var seen: Set<IntentID> = []
    /// Changes since the last reconcile, matched against observation watches.
    var pendingChanges = DirtySet()
    /// Intents with an observation check in flight.
    var checking: Set<IntentID> = []
    /// Intents owed one more observation check (DC 5.4): a commit they watch arrived while a check of theirs was in
    /// flight, whose snapshot may predate the commit, or a check of theirs hit storage trouble and its local backoff
    /// ended. The next reconcile checks them; each reconcile keeps only the live ones (`absorbSnapshot`), so an intent
    /// that settles or goes with a check still owed leaves nothing here on a long-running owner (backbone 9.1).
    var recheckOwed: Set<IntentID> = []
    /// Intents a control operation is writing; their handles are resolved by that operation.
    var controlled: Set<IntentID> = []
    /// Registered waits for intents to settle (`watch(_:)`, handles).
    var waiters: [IntentID: [OutcomeSlot]] = [:]
    /// The loop `runUntilQuiescent()` started as a tracked task, which `stop()` cancels.
    var driven: Task<Void, Never>?
    /// The last timer token handed out.
    var lastToken: UInt64 = 0
    /// The retries of scheduling snapshots that could not be read (`retryScheduling`).
    var schedulingRetry = SchedulingRetry()
    /// What the loop has done so far (tests and diagnostics).
    package internal(set) var statistics = EngineLoopStatistics()

    /// An engine for one owned account.
    package init(
        writer: FencedWriter, readers: ReaderPool, feed: ChangeFeed, kinds: IntentKindRegistry,
        conditions: any WorkConditions, time: TimeSource, jitter: JitterSource = .random,
        context: WriteContextSource = .withoutAttention, limits: RemoteStepLimits = .standard,
        census: ResourceCensus = .standalone(), wallClock: IntentWallClock? = nil, wire: WireGate = WireGate()
    ) {
        self.wallClock = wallClock ?? .mac(of: time)
        self.wire = wire
        self.writer = writer
        self.readers = readers
        self.feed = feed
        self.kinds = kinds
        self.conditions = conditions
        self.time = time
        self.jitter = jitter
        self.context = context
        self.limits = limits
        self.census = census
        clock = .continuous(of: time)
        runner = StepRunner(
            writer: writer, readers: readers, kinds: kinds, conditions: conditions, jitter: jitter, context: context,
            time: time, wire: wire)
        path = conditions.current().path
        credentials = conditions.current().credentials
        /// The engine's start on the bound's clock: a connection already working counts from here.
        let started = self.wallClock.reading()
        startedAt = started
        connection = path == .satisfied ? .since(started) : .down
    }

    /// Runs until the task is cancelled or ownership is lost; open handles then resolve `engineStopped`. An
    /// engine runs once: its writer's lease ends with it, and the next owner builds a new engine.
    ///
    /// It listens to the conditions before it reads them, so a path or credential change made after the engine was
    /// built but before it listened is in the reading and one made after the reading arrives as an event: the
    /// conditions stream replays nothing, and a path that came up in between would otherwise leave the engine offline
    /// until the next change. The commit subscription comes last; the first reconcile reads the store after it.
    package func run() async throws(WorkStop) {
        guard case .notStarted = runState else {
            return
        }
        let mailbox = EngineMailbox()
        runState = .running(mailbox, Activity.currentLabel == nil ? .untracked : .tracked)
        let conditionEvents = conditions.events()
        adopt(conditions.current())
        let subscription = feed.subscribeToEveryCommit()
        let exit = await withTrackedDiscardingTaskGroup(in: time.activity, returning: EngineExit.self) { group in
            group.addTask("work.engine.commits") {
                for await _ in subscription.wakeups {
                    mailbox.signal()
                }
            }
            group.addTask("work.engine.conditions") {
                for await event in conditionEvents {
                    mailbox.post(.condition(event))
                }
            }
            let exit = await loop(mailbox, commits: subscription, group: &group)
            group.cancelAll()
            return exit
        }
        runState = .stopped(exit)
        mailbox.close()
        let open = waiters
        waiters = [:]
        open.values.joined().forEach { $0.resolve(.engineStopped) }
        if case .ownershipLost = exit {
            Log.intents.notice("intent engine stopped: ownership lost")
            throw .ownershipLost
        }
    }

    /// Takes the conditions read when the loop starts as the engine's own. Nothing is tracked before the loop starts, so
    /// no waiting intent is made due here; the loop's acquisition reset covers every live intent, as a recovery would.
    private func adopt(_ snapshot: WorkConditionSnapshot) {
        noteConnection(snapshot.path == .satisfied ? .working : .lost)
        path = snapshot.path
        credentials = snapshot.credentials
    }

    /// A handle that resolves when the intent settles.
    package nonisolated func handle(for id: IntentID) -> IntentHandle {
        IntentHandle(id: id, engine: self)
    }

    /// Registers a wait for the outcome of `id` and returns it; the registration is in place when this returns, so a
    /// caller that acts afterwards (cancels, commits the effect, advances the clock) never races it. An engine that has
    /// stopped hands out a wait already resolved `engineStopped`.
    package func watch(_ id: IntentID) -> IntentWatch {
        let slot = OutcomeSlot()
        if case .stopped = runState {
            slot.resolve(.engineStopped)
        } else {
            waiters[id, default: []].append(slot)
            poke()
        }
        return IntentWatch(id: id, slot: slot)
    }

    /// Starts the loop as a tracked task of the engine's activity unless it has started, and returns once that
    /// activity is quiescent: every tracked task (the loop, its plans, checks and timers, and whatever else runs on
    /// the test's clock) has reached a tracked wait or ended (backbone 3.7). The rows the store then holds stay put
    /// until the next stimulus: a commit, a condition, a clock advance or an answer from a server double.
    ///
    /// Refused when nothing can tell quiescence: the engine runs on the system clocks (`untrackedTime`), its loop was
    /// started by `run()` on a task the activity does not count (`untrackedLoop`), or the caller is itself a tracked
    /// task, which is busy while it waits (`trackedCaller`).
    package func runUntilQuiescent() async throws(QuiescenceRefusal) -> EngineQuiescence {
        guard case .tracked = time.activity else {
            throw .untrackedTime
        }
        guard Activity.currentLabel == nil else {
            throw .trackedCaller
        }
        switch runState {
        case .notStarted:
            driven = time.activity.root("work.intentEngine") { [self] in
                _ = try? await run()
            }
        case .running(_, .untracked):
            throw .untrackedLoop
        case .running(_, .tracked), .stopped:
            break
        }
        await time.activity.quiescent()
        switch runState {
        case .notStarted, .running:
            return .waiting
        case .stopped(.cancelled):
            return .stopped(.cancelled)
        case .stopped(.ownershipLost):
            return .stopped(.ownershipLost)
        }
    }

    /// Cancels the loop `runUntilQuiescent()` started and returns once it has ended; its open handles resolve
    /// `engineStopped`. Does nothing for a loop started by `run()`, whose caller owns its task.
    package func stop() async {
        guard let driven else {
            return
        }
        driven.cancel()
        await driven.value
    }

    /// Asks the loop to look at the store again (after a control operation wrote outside the loop).
    func poke() {
        if case .running(let mailbox, _) = runState {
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
        await watch(id).outcome()
    }

    /// The loop: an initial attempt reset (acquisition), then one reconcile after every wakeup that brought news,
    /// absorbing every event and commit that arrived since the last one first. Cancellation ends it before the
    /// next batch, so the events still queued are dropped with the engine, which keeps nothing in memory that the
    /// next owner needs (backbone 4.4).
    func loop(_ mailbox: EngineMailbox, commits: ChangeSubscription, group: inout TrackedDiscardingTaskGroup) async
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
    func absorb(_ event: EngineEvent, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup) async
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
            case .localRetry(let delay, _): retryCheck(id, after: delay, mailbox: mailbox, group: &group)
            case .notObserved: tracking[id]?.localAttempt = .first
            case .advanced, .awaitingObservation, .retry, .waitForPath, .waitForConnectivity, .waitForCredentials, .superseded:
                break
            }
        case .timerFired(let id, let token):
            switch tracking[id]?.activity {
            case .retrying(token, let action): tracking[id]?.activity = .due(action)
            case .observing(token):
                // The deadline ends the checks: a pending check retry goes, and the read-back starts at the first
                // local attempt, whatever storage trouble the checks before it met.
                dropCheckRetry(of: id)
                tracking[id]?.activity = .due(.readBackObservation)
                tracking[id]?.localAttempt = .first
            case .observing where tracking[id]?.checkRetry?.token == token:
                tracking[id]?.checkRetry = nil
                if recheckOwed.insert(id).inserted {
                    statistics.owedCheck()
                }
            default: break
            }
        case .boundAnswered(let id, let answer):
            boundAnswered(id, answer, mailbox: mailbox, group: &group)
        case .boundDue(let id, let token):
            boundDue(id, token: token, mailbox: mailbox, group: &group)
        case .schedulingRetryDue(let token):
            if schedulingRetry.timer?.token == token {
                schedulingRetry.timer = nil
            }
        case .condition(.path(let status)):
            let recovered = path == .unsatisfied && status == .satisfied
            noteConnection(status == .satisfied ? .working : .lost)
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
        case .condition(.wake), .condition(.networkChanged):
            return await resetAttempts(.recovery)
        case .condition(.retryNow(let id)):
            return await retryNow(id)
        case .poke:
            break
        }
        return .proceed
    }

    /// Applies a plan's completion; `.ownershipLost` ends the loop.
    func finished(
        _ id: IntentID, _ completion: StepCompletion, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup
    ) -> LoopProgress {
        let remote: Bool = if case .running(.remote) = tracking[id]?.activity { true } else { false }
        tracking[id]?.origin = completion.remoteOrigin
        tracking[id]?.stepStop = nil
        tracking[id]?.connectionWait = false
        switch completion {
        case .waitForPath, .waitForConnectivity:
            noteConnection(.lost)
        case .advanced, .awaitingObservation, .retry, .settled, .notObserved, .superseded:
            // A remote step that got an answer shows the connection works.
            if remote, path == .satisfied {
                noteConnection(.working)
            }
        case .localRetry, .waitForCredentials, .ownershipLost:
            break
        }
        switch completion {
        case .advanced, .awaitingObservation:
            // The intent moved on by itself: its next step follows without meeting the bound again.
            break
        case .retry, .localRetry, .waitForPath, .waitForConnectivity, .waitForCredentials, .settled, .notObserved, .superseded,
            .ownershipLost:
            closeBoundGate(id)
        }
        switch completion {
        case .advanced, .awaitingObservation:
            tracking[id]?.activity = .due(.runStep)
            tracking[id]?.localAttempt = .first
        case .retry(let delay, let action):
            startTimer(id, after: delay, then: action, mailbox: mailbox, group: &group)
        case .localRetry(let delay, let action):
            let next = (tracking[id]?.localAttempt ?? .first).next
            tracking[id]?.localAttempt = next
            startTimer(id, after: delay, then: action, mailbox: mailbox, group: &group)
        case .waitForPath(let action):
            tracking[id]?.activity = path == .satisfied ? .due(action) : .waitingForPath(then: action)
            if path != .satisfied {
                boundWaitsForPath(id, bound: tracking[id]?.bound.length, mailbox: mailbox, group: &group)
            }
        case .waitForConnectivity(let backoff, let action):
            guard case .satisfied = path else {
                tracking[id]?.activity = .waitingForPath(then: action)
                boundWaitsForPath(id, bound: tracking[id]?.bound.length, mailbox: mailbox, group: &group)
                break
            }
            let next = (tracking[id]?.localAttempt ?? .first).next
            tracking[id]?.localAttempt = next
            startTimer(id, after: backoff, then: action, mailbox: mailbox, group: &group)
            tracking[id]?.connectionWait = true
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
        dropCheckRetry(of: id)
        dropBound(of: id)
        switch outcome {
        case .succeeded, .failed, .cancelled, .removed, .engineStopped:
            tracking[id] = nil
        case .parked:
            tracking[id]?.activity = .due(.runStep)
            tracking[id]?.origin = .possiblyAttempted
        }
        waiters.removeValue(forKey: id)?.forEach { $0.resolve(outcome) }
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
