package import FabricCore
package import FabricStore
internal import os

/// The durable intent engine of one owned account (backbone 4.4, DC 5.2 to 5.4).
///
/// Constructible only with the account's `FencedWriter`, so executing intents is an owner capability (backbone
/// 3.4). `run()` loads every live intent and schedules it: a serial lane runs strictly one intent at a time in
/// lane order, and a parked or failed head blocks only its own lane (C54); a dependent runs once its
/// dependencies allow; remote steps respect the per-class limits of DC 5.2 and wait for a satisfied path. The
/// loop re-evaluates after every commit, step outcome, retry timer and condition change. Retry instants live in
/// memory and are recomputed from the new process's clock after a restart or handover, with attempts reset
/// (at most once per 60 s per intent, backbone 4.6).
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
    private let feed: ChangeFeed
    /// Path, credential and wake conditions.
    private let conditions: any WorkConditions
    /// The continuous clock of delays and deadlines.
    private let clock: EngineClock
    /// Backoff jitter.
    private let jitter: JitterSource
    /// Concurrency limits of remote steps.
    private let limits: RemoteStepLimits
    /// Runs plans in child tasks.
    private let runner: StepRunner
    /// Whether the loop runs.
    private var runState: EngineRun = .notStarted
    /// Per-intent activity of live intents.
    private var tracking: [IntentID: IntentTracking] = [:]
    /// The network path as last reported.
    private var path: PathStatus
    /// The credential generation as last reported.
    private var credentials: CredentialEpoch
    /// The live rows of the last snapshot.
    private var lastLive: [IntentHeader] = []
    /// Intents this process has seen live.
    private var seen: Set<IntentID> = []
    /// Changes since the last reconcile, matched against observation watches.
    private var pendingChanges = DirtySet()
    /// Intents with an observation check in flight.
    private var checking: Set<IntentID> = []
    /// Intents a control operation is writing; their handles are resolved by that operation.
    private var controlled: Set<IntentID> = []
    /// Handles waiting for intents to settle.
    private var waiters: [IntentID: [CheckedContinuation<IntentOutcome, Never>]] = [:]
    /// The last timer token handed out.
    private var lastToken: UInt64 = 0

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
        runner = StepRunner(writer: writer, readers: readers, conditions: conditions, jitter: jitter, context: context)
        let now = conditions.current()
        path = now.path
        credentials = now.credentials
    }

    /// Runs until the task is cancelled or ownership is lost; open handles then resolve `engineStopped`.
    package func run() async throws(WorkStop) {
        guard case .notStarted = runState else {
            return
        }
        let (events, sink) = AsyncStream<EngineEvent>.makeStream()
        runState = .running(sink)
        let subscription = feed.subscribeToEveryCommit()
        let conditionEvents = conditions.events()
        let exit = await withDiscardingTaskGroup(returning: EngineExit.self) { group in
            group.addTask {
                for await _ in subscription.wakeups {
                    sink.yield(.storeChanged(subscription.drain()))
                }
            }
            group.addTask {
                for await event in conditionEvents {
                    sink.yield(.condition(event))
                }
            }
            let exit = await loop(events, sink: sink, group: &group)
            group.cancelAll()
            return exit
        }
        runState = .stopped
        sink.finish()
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
        if case .running(let sink) = runState {
            sink.yield(.poke)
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

    /// The loop: an initial attempt reset (acquisition), then one reconcile after every event.
    private func loop(
        _ events: AsyncStream<EngineEvent>, sink: AsyncStream<EngineEvent>.Continuation,
        group: inout DiscardingTaskGroup
    ) async -> EngineExit {
        guard await resetAttempts(onlyEligible: false) else {
            return .ownershipLost
        }
        guard await reconcile(sink: sink, group: &group) else {
            return .ownershipLost
        }
        for await event in events {
            guard await absorb(event, sink: sink, group: &group), await reconcile(sink: sink, group: &group) else {
                return .ownershipLost
            }
        }
        return .cancelled
    }

    /// Updates the in-memory state for one event; `false` when ownership was lost.
    private func absorb(
        _ event: EngineEvent, sink: AsyncStream<EngineEvent>.Continuation, group: inout DiscardingTaskGroup
    ) async -> Bool {
        switch event {
        case .storeChanged(let records):
            records.forEach { pendingChanges.formUnion($0.changes) }
        case .stepFinished(let id, let completion):
            return finished(id, completion, sink: sink, group: &group)
        case .observationChecked(let id, let completion):
            checking.remove(id)
            switch completion {
            case .ownershipLost: return false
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
                return await resetAttempts(onlyEligible: true)
            }
        case .condition(.credentials(let epoch)):
            credentials = epoch
            makeDue { activity in
                guard case .waitingForCredentials(let observed, let action) = activity, observed != epoch else { return nil }
                return action
            }
        case .condition(.wake):
            return await resetAttempts(onlyEligible: true)
        case .poke:
            break
        }
        return true
    }

    /// Applies a plan's completion; `false` when ownership was lost.
    private func finished(
        _ id: IntentID, _ completion: StepCompletion, sink: AsyncStream<EngineEvent>.Continuation,
        group: inout DiscardingTaskGroup
    ) -> Bool {
        switch completion {
        case .advanced(let origin):
            tracking[id]?.activity = .due(.runStep)
            tracking[id]?.origin = origin
            tracking[id]?.localFailures = 0
        case .awaitingObservation:
            tracking[id]?.activity = .due(.runStep)
            tracking[id]?.localFailures = 0
        case .retry(let delay, let action):
            tracking[id]?.origin = .possiblyAttempted
            startTimer(id, after: delay, then: action, sink: sink, group: &group)
        case .localRetry:
            let failures = (tracking[id]?.localFailures ?? 0) + 1
            tracking[id]?.localFailures = failures
            let attempt = (try? RetryAttempt(failures)) ?? .first
            let profile = lastLive.first { $0.id == id }.flatMap { kinds.kind($0.kind)?.behaviour.profile } ?? .maintenance
            startTimer(
                id, after: RetryPolicy.backoff(profile: profile, attempt: attempt, jitter: jitter.next()), then: .runStep,
                sink: sink, group: &group)
        case .waitForPath(let action):
            tracking[id]?.activity = path == .satisfied ? .due(action) : .waitingForPath(then: action)
        case .waitForCredentials(let epoch, let action):
            tracking[id]?.activity =
                credentials == epoch ? .waitingForCredentials(after: epoch, then: action) : .due(action)
        case .settled(let outcome):
            settle(id, outcome)
        case .notObserved, .superseded:
            tracking[id]?.activity = .due(.runStep)
            tracking[id]?.origin = .possiblyAttempted
        case .ownershipLost:
            return false
        }
        return true
    }

    /// Reads a snapshot and starts every plan the lanes, dependencies, path and slots allow; `false` when
    /// ownership was lost.
    private func reconcile(sink: AsyncStream<EngineEvent>.Continuation, group: inout DiscardingTaskGroup) async -> Bool {
        let waited = Set(waiters.keys)
        let snapshot: EngineSnapshot
        do {
            snapshot = try await readers.read { snapshot throws(StoreFailure) in
                try EngineSnapshotReader.read(waitingFor: waited, in: snapshot)
            }.value
        } catch {
            Log.intents.error("intent engine could not read the store: \(String(describing: error), privacy: .public)")
            return true
        }
        absorbSnapshot(snapshot)
        let touched = EngineSnapshotReader.touched(snapshot.watches, by: pendingChanges)
        pendingChanges = DirtySet()
        let schedule = LaneSchedule(snapshot)
        for header in snapshot.headers {
            guard case .known(let registered, let placement) = kinds.compatibility(of: header) else {
                continue
            }
            let current = tracking[header.id] ?? IntentTracking()
            tracking[header.id] = current
            switch header.state {
            case .pending:
                guard schedule.mayRun(header), case .due(let action) = current.activity else {
                    continue
                }
                startDue(header, registered, placement, action: action, sink: sink, group: &group)
            case .awaitingObservation:
                observe(header, registered, placement, touched: touched.contains(header.id), sink: sink, group: &group)
            case .parked, .failed, .succeeded, .cancelled:
                continue
            }
        }
        return true
    }

    /// Records a snapshot's live set and resolves handles of intents that settled.
    private func absorbSnapshot(_ snapshot: EngineSnapshot) {
        lastLive = snapshot.headers
        let live = Dictionary(snapshot.headers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        seen.formUnion(live.keys)
        let busy = checking.union(controlled).union(
            tracking.compactMap { id, entry in
                guard case .running = entry.activity else { return nil }
                return id
            })
        tracking = tracking.filter { live[$0.key] != nil || busy.contains($0.key) }
        for id in waiters.keys where !busy.contains(id) {
            if let header = live[id] {
                switch (header.state, header.parkReason, header.terminalReason) {
                case (.parked, .known(let reason), _): settle(id, .parked(reason))
                case (.failed, _, .known(let reason)): settle(id, .failed(reason))
                default: continue
                }
                continue
            }
            switch snapshot.settledWaits[id] {
            case .kept(.succeeded): settle(id, .succeeded)
            case .kept(.cancelled): settle(id, .cancelled)
            case .noRow(.tombstoned): settle(id, .removed)
            case .noRow(.none) where seen.contains(id): settle(id, .removed)
            default: continue
            }
        }
    }

    /// Starts the due action of a pending lane head.
    private func startDue(
        _ header: IntentHeader, _ registered: RegisteredKind, _ placement: StepPlacement, action: RetryAction,
        sink: AsyncStream<EngineEvent>.Continuation, group: inout DiscardingTaskGroup
    ) {
        let planned: PlannedAction
        switch (placement, action) {
        case (.local(.ordinary), _):
            start(header, registered, .local, slot: .local, sink: sink, group: &group)
            return
        case (.local(.freezesRequest), _):
            planned = .freezeThenRemote
        case (.remote, .verifyStep):
            planned = .verify
        case (.remote, .runStep), (.remote, .readBackObservation):
            planned = .remote(tracking[header.id]?.origin ?? .possiblyAttempted)
        }
        guard case .satisfied = path else {
            tracking[header.id]?.activity = .waitingForPath(then: action)
            return
        }
        let pool = pool(of: header, registered)
        guard limits.admits(pool, inUse: remoteSlotsInUse()) else {
            return
        }
        start(header, registered, planned, slot: .remote(pool), sink: sink, group: &group)
    }

    /// Starts watching an awaiting intent, checks it after matching changes, and reads back at its deadline.
    private func observe(
        _ header: IntentHeader, _ registered: RegisteredKind, _ placement: StepPlacement, touched: Bool,
        sink: AsyncStream<EngineEvent>.Continuation, group: inout DiscardingTaskGroup
    ) {
        switch tracking[header.id]?.activity {
        case .due(.readBackObservation):
            guard case .satisfied = path else {
                tracking[header.id]?.activity = .waitingForPath(then: .readBackObservation)
                return
            }
            let pool = pool(of: header, registered)
            guard limits.admits(pool, inUse: remoteSlotsInUse()) else {
                return
            }
            start(header, registered, .observationDeadline, slot: .remote(pool), sink: sink, group: &group)
        case .due:
            lastToken += 1
            let token = lastToken
            tracking[header.id]?.activity = .observing(token: token)
            if case .remote(_, .observation(let deadline)) = placement {
                let clock = clock
                let id = header.id
                group.addTask {
                    do {
                        try await clock.sleep(deadline)
                    } catch {
                        return
                    }
                    sink.yield(.timerFired(id, token: token))
                }
            }
            check(header, registered, sink: sink, group: &group)
        case .observing where touched:
            check(header, registered, sink: sink, group: &group)
        default:
            return
        }
    }

    /// Spawns one observation check unless one is in flight.
    private func check(
        _ header: IntentHeader, _ registered: RegisteredKind, sink: AsyncStream<EngineEvent>.Continuation,
        group: inout DiscardingTaskGroup
    ) {
        guard checking.insert(header.id).inserted else {
            return
        }
        let plan = StepPlan(header: header, kind: registered, action: .checkObservation, localFailures: 0)
        let runner = runner
        group.addTask {
            sink.yield(.observationChecked(plan.header.id, await runner.perform(plan)))
        }
    }

    /// Spawns a plan in a child task.
    private func start(
        _ header: IntentHeader, _ registered: RegisteredKind, _ action: PlannedAction, slot: SlotClaim,
        sink: AsyncStream<EngineEvent>.Continuation, group: inout DiscardingTaskGroup
    ) {
        tracking[header.id]?.activity = .running(slot)
        let plan = StepPlan(
            header: header, kind: registered, action: action, localFailures: tracking[header.id]?.localFailures ?? 0)
        let runner = runner
        group.addTask {
            sink.yield(.stepFinished(plan.header.id, await runner.perform(plan)))
        }
    }

    /// Waits `delay`, then makes the intent due for `action` (unless its token was replaced meanwhile).
    private func startTimer(
        _ id: IntentID, after delay: Duration, then action: RetryAction, sink: AsyncStream<EngineEvent>.Continuation,
        group: inout DiscardingTaskGroup
    ) {
        lastToken += 1
        let token = lastToken
        tracking[id]?.activity = .retrying(token: token, then: action)
        let clock = clock
        group.addTask {
            do {
                try await clock.sleep(delay)
            } catch {
                return
            }
            sink.yield(.timerFired(id, token: token))
        }
    }

    /// Resolves the handles of a settled intent and forgets it.
    private func settle(_ id: IntentID, _ outcome: IntentOutcome) {
        switch outcome {
        case .succeeded, .failed, .cancelled, .removed, .engineStopped: tracking[id] = nil
        case .parked: tracking[id]?.activity = .due(.runStep)
        }
        waiters.removeValue(forKey: id)?.forEach { $0.resume(returning: outcome) }
    }

    /// Makes every intent whose activity `transform` maps to an action due for that action.
    private func makeDue(_ transform: (IntentActivity) -> RetryAction?) {
        for (id, entry) in tracking {
            if let action = transform(entry.activity) {
                tracking[id]?.activity = .due(action)
            }
        }
    }

    /// Resets the attempts of live intents (acquisition: all; path recovery and wake: those not reset in the
    /// last 60 s) in one bookkeeping transaction, and cuts their retry delays short; `false` when fenced.
    private func resetAttempts(onlyEligible: Bool) async -> Bool {
        let now = clock.elapsed()
        let rows: [IntentHeader]
        if onlyEligible {
            rows = lastLive
        } else {
            do {
                rows = try await readers.read { snapshot throws(StoreFailure) in
                    try snapshot.query(IntentHeaderQuery.live, NoBindings())
                }.value
            } catch {
                return true
            }
        }
        let known = rows.filter { header in
            guard case .known = kinds.compatibility(of: header) else { return false }
            return true
        }
        let eligible = known.filter { header in
            guard onlyEligible else { return true }
            switch tracking[header.id]?.lastReset ?? .never {
            case .never: return true
            case .at(let instant): return now - instant >= RetryPolicy.attemptResetInterval
            }
        }
        let reset = eligible.filter { $0.attempts > 0 }.map(\.id)
        if let first = reset.first {
            do {
                _ = try await writer.write(.intent(first, TraceID.random()), context: context.context()) {
                    txn throws(StoreFailure) in
                    for id in reset {
                        try txn.execute(IntentRowStatement.resetAttempts, id.bytes, effect: .bookkeeping)
                    }
                }
            } catch .fenced {
                return false
            } catch {
                Log.intents.error("attempt reset not written: \(String(describing: error), privacy: .public)")
                return true
            }
        }
        for header in eligible {
            var entry = tracking[header.id] ?? IntentTracking()
            entry.lastReset = .at(now)
            if case .retrying(_, let action) = entry.activity, reset.contains(header.id) {
                entry.activity = .due(action)
            }
            tracking[header.id] = entry
        }
        return true
    }

    /// The remote slots held by running plans.
    private func remoteSlotsInUse() -> [RemotePool] {
        tracking.values.compactMap { entry in
            guard case .running(.remote(let pool)) = entry.activity else { return nil }
            return pool
        }
    }

    /// The remote pool of an intent (DC 5.2).
    private func pool(of header: IntentHeader, _ registered: RegisteredKind) -> RemotePool {
        if case .maintenance = registered.behaviour.profile {
            return .maintenance
        }
        switch header.lane {
        case .independent:
            return .independent
        case .serial(let text, _):
            switch LaneKind(storedText: text) {
            case .room, .call: return .roomLanes
            case .independent, .sharedDocument, .accountSecurity, .identityGate, .signatureUploads, .none:
                return .otherSerialLanes
            }
        }
    }
}
