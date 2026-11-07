package import FabricAPI
package import FabricCore

/// What the sync engine is doing; published to presentation and the watchdog (DC 6.3; Law 15).
package enum SyncActivity: Sendable, Equatable {
    /// Waiting for the server inside a request.
    case polling(SyncPhase)
    /// Applying a received response.
    case applying
    /// Waiting before the next request.
    case backingOff(BackoffCause)
    /// Cannot proceed until something outside the engine changes.
    case blocked(SyncBlocker)
}

/// Which request the engine is in.
package enum SyncPhase: Sendable, Equatable {
    /// The skeleton request of a new stream.
    case skeleton
    /// An incremental request from the stored position.
    case incremental
}

/// Why the engine waits.
package enum BackoffCause: Sendable, Equatable {
    /// A classified request or storage failure under `RetryPolicy`.
    case failure(FailureClass)
    /// Responses returned immediately without advancing the position (DC 6.3 step 6).
    case nonAdvancing(consecutive: Int)
    /// The document could not be parsed; counts identical failures.
    case unreadable(consecutive: Int)
}

/// External conditions that stop the engine.
package enum SyncBlocker: Sendable, Equatable {
    /// No satisfied network path: the request waits for one.
    case offline
    /// Credentials are being refreshed, or the user must act (EI decides).
    case credentials(CredentialWait)
    /// Storage cannot be written.
    case storage(StorageHealth)
    /// The server refused for a resource limit (`M_RESOURCE_LIMIT_EXCEEDED`); retried under the maintenance profile.
    case resourceLimit
}

/// Why credentials block the engine.
package enum CredentialWait: Sendable, Equatable {
    /// The token was rejected and EI's refresh runs.
    case refreshing
    /// The account needs the user (locked, suspended, interactive authentication).
    case userActionRequired
}

/// Why storage blocks the engine.
package enum StorageHealth: Sendable, Equatable {
    /// The disk is full.
    case full
    /// A transient storage failure (I/O, busy, the sealing key unavailable).
    case unavailable
}

/// Freshness of the store relative to the server, shown with every list and timeline (DC 6.3; timeline mode 11,
/// STARTUP-06).
///
/// The engine reports `neverLoaded` before each request until the skeleton's final segment commits, `catchingUp` from
/// the start of a run over a loaded store and while a response after a gap is applied, `live` once a response is
/// applied in full, and `offline` when its requests find no usable path. The account runtime adds what the engine
/// cannot see (FabricRuntime `FreshnessFacts`): the process's path, whose loss holds requests at the coordinator's gate
/// without failing them, and an unreachable server; it reports the result to the app's freshness board (CR-W13-164).
package enum StreamFreshness: Sendable, Equatable {
    /// A response was applied in full, so the stored position is the server's latest answer; long polls keep it so.
    case live
    /// Not yet current, since this commit: an engine run over a loaded store has not applied its first response yet,
    /// or the units of a response after a gap in ownership or wakefulness are being applied.
    case catchingUp(since: CommitSeq)
    /// No satisfied path, or the server is unreachable.
    case offline
    /// No batch has ever been committed for this account.
    case neverLoaded
}

/// The engine's health as the account's health surfaces show it (DC 6.3 failure table).
package enum SyncHealth: Sendable, Equatable {
    /// Requests succeed.
    case healthy
    /// Three consecutive attempts failed without reaching the server's answer.
    case serverUnreachable
    /// Five consecutive responses could not be read (backbone 2.7).
    case unreadableResponses
    /// The server refuses `/sync` for a resource limit (`M_RESOURCE_LIMIT_EXCEEDED`), with the contact and the message
    /// the error carried (DC 6.3; CR-W6-16); the engine keeps retrying under the maintenance profile.
    case resourceLimited(ResourceLimit)
}

/// One unit of progress the watchdog counts (backbone 6.4): a committed segment, a completed request, or response
/// bytes received, so a slow download is progress and only a silent request is ever restarted (attack R1-P2).
package enum SyncProgress: Sendable, Equatable {
    /// A unit committed, with how long its transaction took on the monotonic clock (the segment target is 200 ms,
    /// backbone 2.2; reported for the bench and the profile, never used to decide anything).
    case segmentCommitted(index: Int, transaction: Duration)
    /// A request completed (answered or failed).
    case requestCompleted
    /// The running request has received this many response bytes.
    case responseBytes(Int)
}

/// Where the engine reports its activity, health, freshness and progress (PN's supervisor and watchdog, presentation);
/// FabricRuntime adapts it to the supervisor's `LivenessReporter` (backbone 6.4) and its freshness, health and commits
/// to the lease's `AccountFreshness`, which feeds the app's freshness board (CR-W13-164).
package protocol SyncObserver: Sendable {
    /// The engine's activity changed.
    func activity(_ activity: SyncActivity)
    /// The engine made progress.
    func progressed(_ progress: SyncProgress)
    /// The engine's health changed.
    func health(_ health: SyncHealth)
    /// The stream's freshness changed.
    func freshness(_ freshness: StreamFreshness)
    /// A committed unit held malformed timeline items, delivered by the request carrying `trace` (backbone 7.1, 8.2;
    /// PN-S15): reported once per committed unit, beside its log line.
    func malformedTimeline(_ items: MalformedTimelineItems, trace: TraceID)
}

/// Observers that keep no record of malformed items: the log line is their only trace.
extension SyncObserver {
    /// Ignored.
    package func malformedTimeline(_ items: MalformedTimelineItems, trace: TraceID) {}
}

/// An observer that discards everything.
package struct SilentSyncObserver: SyncObserver {
    /// The observer.
    package init() {}

    /// Discards the activity.
    package func activity(_ activity: SyncActivity) {}
    /// Discards the progress.
    package func progressed(_ progress: SyncProgress) {}
    /// Discards the health.
    package func health(_ health: SyncHealth) {}
    /// Discards the freshness.
    package func freshness(_ freshness: StreamFreshness) {}
}
