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
    /// The local attempt the next plan is: `.first` after progress, one more after each storage trouble.
    var localAttempt: RetryAttempt = .first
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
    func admits(_ pool: RemotePool, inUse: [RemotePool]) -> Bool {
        guard inUse.count < total else {
            return false
        }
        let sharing = inUse.filter { $0 == pool }.count
        switch pool {
        case .roomLanes: return sharing < roomLanes
        case .independent: return sharing < independent
        case .maintenance: return sharing < maintenance
        case .otherSerialLanes: return true
        }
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
    /// The conditions changed.
    case condition(WorkConditionEvent)
    /// Something outside the loop wants a reconcile (a handle, a control operation).
    case poke
}

/// Whether the engine's loop runs.
enum EngineRun: Sendable {
    /// `run()` has not been called.
    case notStarted
    /// The loop runs; events go to this continuation.
    case running(AsyncStream<EngineEvent>.Continuation)
    /// The loop ended.
    case stopped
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
    /// Every live row (pending, awaiting, parked, failed) in creation order.
    let headers: [IntentHeader]
    /// Every dependency row.
    let dependencies: [DependencyRow]
    /// Every watch row.
    let watches: [WatchRow]
    /// What the store says about intents that handles wait for and that are not live.
    let settledWaits: [IntentID: SettledWait]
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
