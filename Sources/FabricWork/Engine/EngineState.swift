internal import FabricCore
internal import FabricStore

/// What the engine knows about one live intent in this process; nothing here survives a restart, and nothing
/// here is needed for correctness after one (backbone 4.4: "Nothing is in memory only").
struct IntentTracking: Sendable {
    /// What the engine is doing with the intent.
    var activity: IntentActivity = .due(.runStep)
    /// Who prepared the current remote step.
    var origin: RemoteOrigin = .possiblyAttempted
    /// When the engine last reset the intent's attempts (backbone 4.6: at most once per 60 s).
    var lastReset: ResetHistory = .never
    /// The local attempt the next plan is: `.first` after progress and when an observation's deadline makes its
    /// read-back due, one more after each storage trouble.
    var localAttempt: RetryAttempt = .first
    /// Whether the intent's current pause follows a connection failure on a satisfied path (`waitForConnectivity`),
    /// counted only in `localAttempt`: a recovery the engine admits for it ends that pause too (`resetAttempts`).
    var connectionWait = false
    /// The timer that ends the local backoff of an observation check that hit storage trouble, while that timer is the
    /// one to act on; the observation's deadline timer keeps its own token in `activity`. One per intent: the engine
    /// cancels it whenever it replaces or drops it (`IntentEngine.dropCheckRetry(of:)`).
    var checkRetry: EngineTimer?
    /// The signal that stops the plan in flight, while one runs (`IntentEngine.start`): notified once a snapshot no
    /// longer holds the intent's row, so a step whose intent was cancelled, deleted or withdrawn ends its request at once
    /// instead of running it to the server's answer for a result it can no longer record.
    var stepStop: WakeSignal?
    /// Its connectivity bound's deadline, gate and work (`IntentEngine.boundAdmits`); unused by a kind without a bound.
    var bound = BoundTracking()
}

/// A timer of the engine that can be cancelled (`IntentEngine.startCancellableTimer`): its token, which the event it
/// posts carries, and the signal that ends its wait early, so a timer the engine replaced or dropped returns at once
/// without posting instead of sleeping out its delay beside the one that replaced it.
struct EngineTimer: Sendable {
    /// The token of the event it posts.
    let token: UInt64
    /// Notified to cancel it.
    let cancellation: WakeSignal

    /// Ends the timer's wait: it returns without posting.
    func cancel() {
        cancellation.notify()
    }
}

/// The retries of scheduling snapshots the engine could not read (`IntentEngine.retryScheduling`).
struct SchedulingRetry: Sendable {
    /// The local attempt the next failed read counts as: `.first` after a read that worked.
    var attempt: RetryAttempt = .first
    /// The backoff timer that reads again; at most one runs.
    var timer: EngineTimer?
}

/// The engine's activity for one intent.
enum IntentActivity: Sendable, Equatable {
    /// Ready: the action starts as soon as the lane, dependencies, path and slots allow.
    case due(RetryAction)
    /// A plan is in flight, holding this slot.
    case running(SlotClaim)
    /// Waiting for a retry delay; the timer with `token` makes it due again.
    case retrying(token: UInt64, then: RetryAction)
    /// Waiting for a satisfied path.
    case waitingForPath(then: RetryAction)
    /// Waiting for a credential generation after `after`.
    case waitingForCredentials(after: CredentialEpoch, then: RetryAction)
    /// Awaiting observation; the deadline timer with `token` (if the step has one) starts the read-back.
    case observing(token: UInt64)
}

/// The slot a running plan holds.
enum SlotClaim: Sendable, Hashable {
    /// Local work: no remote slot (local steps serialise through the writer anyway).
    case local
    /// A remote step (or a freezing step with its remote step) in this pool.
    case remote(RemotePool)
}

/// The concurrency pools of remote steps (DC 5.2).
enum RemotePool: Sendable, Hashable {
    /// Room and call lanes: one per lane, a shared cap per account.
    case roomLanes
    /// Independent intents.
    case independent
    /// `maintenance`-profile intents, whatever their lane.
    case maintenance
    /// Other serial lanes (shared documents, account security, identity gate, signature uploads): one per
    /// lane by construction.
    case otherSerialLanes
}

/// When an intent's attempts were last reset.
enum ResetHistory: Sendable, Equatable {
    /// Not in this process.
    case never
    /// At this time on the engine's clock.
    case at(Duration)
}

/// The engine's concurrency limits for remote steps (backbone 4.4, DC 5.2).
package struct RemoteStepLimits: Sendable, Hashable {
    /// Remote steps in flight per account.
    package let total: Int
    /// Room and call lanes together.
    package let roomLanes: Int
    /// Independent intents.
    package let independent: Int
    /// `maintenance`-profile intents.
    package let maintenance: Int

    /// Limits from their parts.
    package init(total: Int, roomLanes: Int, independent: Int, maintenance: Int) {
        self.total = total
        self.roomLanes = roomLanes
        self.independent = independent
        self.maintenance = maintenance
    }

    /// The values of DC 5.2: 8 in total, 6 room lanes, 4 independent, 1 maintenance.
    package static let standard = RemoteStepLimits(total: 8, roomLanes: 6, independent: 4, maintenance: 1)

    /// Whether one more step of `pool` fits next to the slots in use.
    func admits(_ pool: RemotePool, inUse: SlotUsage) -> Bool {
        guard inUse.total < total else {
            return false
        }
        let sharing = inUse.count(of: pool)
        switch pool {
        case .roomLanes: return sharing < roomLanes
        case .independent: return sharing < independent
        case .maintenance: return sharing < maintenance
        case .otherSerialLanes: return true
        }
    }
}

/// The remote slots running plans hold, counted once per reconcile and kept current as the reconcile starts
/// plans, so admitting one more step costs a lookup rather than a walk over every tracked intent (with thousands
/// of due intents that walk made each reconcile quadratic).
struct SlotUsage: Sendable, Equatable {
    /// Slots held per pool.
    private var byPool: [RemotePool: Int] = [:]
    /// Slots held in every pool together.
    private(set) var total = 0

    /// The slots the running plans in `tracking` hold, counting the entries it visited in `statistics`: the only way
    /// to count the slots in use is a counted pass, so a reconcile that recounted them for each due intent shows as
    /// visits quadratic in the queue (backbone 9.1).
    init<Entries: Sequence<IntentTracking>>(_ tracking: Entries, counting statistics: inout EngineLoopStatistics) {
        var visited = 0
        for entry in tracking {
            visited &+= 1
            if case .running(.remote(let pool)) = entry.activity {
                claim(pool)
            }
        }
        statistics.visited(trackingEntries: visited)
    }

    /// Slots held in `pool`.
    func count(of pool: RemotePool) -> Int {
        byPool[pool, default: 0]
    }

    /// Records one more slot held in `pool`.
    mutating func claim(_ pool: RemotePool) {
        byPool[pool, default: 0] += 1
        total += 1
    }
}

/// One event of the engine's loop.
enum EngineEvent: Sendable {
    /// Commits happened, with what they changed.
    case storeChanged([CommitRecord])
    /// A plan finished.
    case stepFinished(IntentID, StepCompletion)
    /// An observation check finished.
    case observationChecked(IntentID, StepCompletion)
    /// A retry or observation timer fired.
    case timerFired(IntentID, token: UInt64)
    /// A connectivity bound's read or hold finished (`IntentEngine.boundAnswered`).
    case boundAnswered(IntentID, BoundAnswer)
    /// The bound timer with `token` fired.
    case boundDue(IntentID, token: UInt64)
    /// The backoff of the scheduling retry timer with `token`, started after a scheduling snapshot that could not be
    /// read, ended.
    case schedulingRetryDue(token: UInt64)
    /// The conditions changed.
    case condition(WorkConditionEvent)
    /// Something outside the loop wants a reconcile (a handle, a control operation).
    case poke
}

/// What an engine's loop has done, counted for tests and diagnostics: the loop reads one snapshot per batch of
/// events that queued while it was busy, never one per event, and none once it is cancelled (backbone 9.1).
package struct EngineLoopStatistics: Sendable, Equatable {
    /// Snapshots read for scheduling, the initial one included.
    package private(set) var reconciles = 0
    /// The most events one batch absorbed before its snapshot.
    package private(set) var largestBatch = 0
    /// Events absorbed in all batches.
    package private(set) var eventsAbsorbed = 0
    /// Live rows the scheduling snapshots read, summed over the snapshots.
    package private(set) var rowsRead = 0
    /// The SQLite steps of the scheduling snapshots, summed: with `rowsRead`, the counted work of reconciling, which
    /// must read each live row once per snapshot (backbone 9.1; docs/TESTING.md rule 4).
    package private(set) var snapshotSteps: Int64 = 0
    /// Plans started in child tasks: steps, read-backs and observation deadlines (observation checks excluded).
    package private(set) var plansStarted = 0
    /// Entries of the in-memory tracking table the reconciles' passes visited, summed: the busy scan and the
    /// forgetting of rows no longer live (`absorbSnapshot`) and the count of the slots in use (`SlotUsage`). With
    /// `rowsRead`, the in-memory work of admission, which SQLite steps do not see: each pass visits each entry once
    /// per reconcile, so the visits stay within a small multiple of the rows read (backbone 9.1; docs/TESTING.md
    /// rule 4). It decides nothing.
    package private(set) var trackingVisits = 0
    /// Observation checks owed (`IntentEngine.recheckOwed`, DC 5.4): asked for while a check of the same intent was in
    /// flight, or due after a check's storage trouble. Each one is checked by the next reconcile unless its intent
    /// settled or went first. Internal: FabricWork's own tests read it.
    private(set) var checksOwed = 0

    /// Nothing done yet.
    init() {}

    /// Counts one observation check owed.
    mutating func owedCheck() {
        checksOwed += 1
    }

    /// Counts one snapshot read for scheduling.
    mutating func reconciled() {
        reconciles += 1
    }

    /// Counts what a scheduling snapshot read: `rows` live rows in `steps` SQLite steps.
    mutating func read(rows: Int, steps: Int64) {
        rowsRead += rows
        snapshotSteps &+= steps
    }

    /// Records a batch of `count` events absorbed together.
    mutating func absorbed(batchOf count: Int) {
        largestBatch = max(largestBatch, count)
        eventsAbsorbed += count
    }

    /// Counts one plan started.
    mutating func started() {
        plansStarted += 1
    }

    /// Counts `count` entries of the tracking table one pass visited.
    mutating func visited(trackingEntries count: Int) {
        trackingVisits &+= count
    }
}

/// Whether the engine's loop runs.
enum EngineRun: Sendable {
    /// `run()` has not been called.
    case notStarted
    /// The loop runs; events go to this mailbox. `counting` says whether the task running it is a tracked task.
    case running(EngineMailbox, LoopCounting)
    /// The loop ended, for this reason.
    case stopped(EngineExit)
}

/// Whether the task that runs an engine's loop is a tracked task (backbone 3.7), so that quiescence covers the loop.
enum LoopCounting: Sendable {
    /// `run()` was called on a tracked task (`runUntilQuiescent()`, a tracked runtime).
    case tracked
    /// `run()` was called on a task no activity counts.
    case untracked
}

/// What `IntentEngine.runUntilQuiescent()` found once everything had reached a wait.
package enum EngineQuiescence: Sendable, Equatable {
    /// The loop runs and waits for its next stimulus: every intent it could start has started and reached a wait or
    /// finished.
    case waiting
    /// The loop has ended.
    case stopped(EngineStop)
}

/// Why an engine's loop ended.
package enum EngineStop: Sendable, Equatable {
    /// Its task was cancelled.
    case cancelled
    /// The writer was fenced: another process owns the store.
    case ownershipLost
}

/// Why `IntentEngine.runUntilQuiescent()` cannot tell quiescence.
package enum QuiescenceRefusal: Error, Sendable, Equatable {
    /// The engine runs on clocks whose activity counts nothing (the system clocks): nothing tells when it is quiescent.
    case untrackedTime
    /// The loop was started by `run()` on a task its activity does not count, so the loop's own work is not seen.
    case untrackedLoop
    /// The caller is a tracked task: it is busy itself, so the activity would never be quiescent while it waits.
    case trackedCaller
}

/// Whether the loop goes on after handling one event.
enum LoopProgress: Sendable, Equatable {
    /// Keep going.
    case proceed
    /// The writer was fenced: stop.
    case ownershipLost
}

/// Why the loop ended.
enum EngineExit: Sendable {
    /// The writer was fenced.
    case ownershipLost
    /// The task was cancelled.
    case cancelled
}

/// What the loop learns from one snapshot.
struct EngineSnapshot: Sendable {
    /// Every live row (pending, awaiting, parked, failed) in start order (`StartOrdering`), in the buffer the query
    /// read them into, counted in `work.engineSnapshotRows` (`LiveRowBuffer`).
    let headers: LiveRows
    /// Every dependency row.
    let dependencies: [DependencyRow]
    /// Every watch row.
    let watches: [WatchRow]
    /// What the store says about intents that handles wait for and that are not live.
    let settledWaits: [IntentID: SettledWait]
    /// The SQLite steps the snapshot's statements ran (`EngineLoopStatistics.snapshotSteps`).
    let statementSteps: Int64
    /// The snapshot's count in the engine's census, released when the last copy of the snapshot goes.
    let holding: SnapshotHolding
}

/// One scheduling snapshot as the engine's census counts it (backbone 6.4, 9.1): one live `work.engineSnapshots` from the
/// read that made it until its last copy goes; its rows count in `work.engineSnapshotRows` (a count of rows, not bytes)
/// for as long as their `LiveRowBuffer` storage lives (`LiveRows`). A reconcile holds one snapshot and drops it before
/// the next, and its rows stay in the one storage the query read them into, so the rows meter peaks at one snapshot's
/// rows (plus the waited-for headers `WaitedHeaders` keeps beside it) and both read zero between reconciles; a snapshot
/// kept past its reconcile, or a second `LiveRowBuffer` storage of its rows (a copy of the buffer that one side then
/// changes), shows as an exact count instead of a footprint reading. Other copies of the rows are not seen here: a plain
/// array built from them while the reader orders them shows only in the counted reader test, as the extra reads of a
/// pass the reader adds, and not when it takes the place of a pass the reader already makes; an array built from the
/// snapshot's `LiveRows` afterwards (`Array(snapshot.headers)` in `IntentEngine.absorbSnapshot` or in the start loop of
/// `IntentEngine.reconcile`) is not counted at all. Review keeps those out, not a count.
final class SnapshotHolding: Sendable {
    /// The snapshot's place in `work.engineSnapshots`.
    private let live: LiveToken

    /// Counts one snapshot in `census` until this holding goes.
    init(census: ResourceCensus) {
        live = census.counter(CensusName("work.engineSnapshots")).token()
    }
}

/// The headers of the live intents that handles wait for, kept while a reconcile absorbs its snapshot so their parks
/// and failures settle the handles (`IntentEngine.absorbSnapshot`). Every header kept counts in
/// `work.engineSnapshotRows` beside the snapshot's own rows until the map goes: the map once kept every live header,
/// a second copy of a large catch-up's rows, and with this count that copy shows as a doubled peak instead of a
/// footprint reading.
struct WaitedHeaders {
    /// The kept headers by intent.
    private var headers: [IntentID: IntentHeader] = [:]
    /// The kept headers' count in the census.
    private let held: HeldAmount

    /// Keeping nothing, counted in `census`.
    init(census: ResourceCensus) {
        held = HeldAmount(in: census.heldBytes(CensusName("work.engineSnapshotRows")))
    }

    /// Keeps `header` unless a header of its intent is kept already (the first one stands).
    mutating func keep(_ header: IntentHeader) {
        guard headers[header.id] == nil else {
            return
        }
        headers[header.id] = header
        held.holds(headers.count)
    }

    /// The kept header of `id`, if any.
    subscript(id: IntentID) -> IntentHeader? {
        headers[id]
    }
}

/// The stored state of a waited-for intent that is not live.
enum SettledWait: Sendable, Equatable {
    /// A row kept with this state (succeeded for display).
    case kept(IntentState)
    /// No row; `imported` tells whether a command with this ID was imported.
    case noRow(imported: ImportEvidence)
}

/// Whether the store shows that a command was imported.
enum ImportEvidence: Sendable, Equatable {
    /// An `imported_command` tombstone exists.
    case tombstoned
    /// None exists (not imported yet, or pruned).
    case none
}
