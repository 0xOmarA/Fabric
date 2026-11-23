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
/// applied in full, and `offline` when its requests fail at the connection so fast that it backs off. The account
/// runtime adds what the engine cannot see (FabricRuntime `FreshnessFacts`): the process's path, whose loss holds
/// requests at the coordinator's gate without failing them, and the coordinator's connectivity of the homeserver
/// (ES 1.3.7), which says when no request reaches it while the path is up; it reports the result to the app's freshness
/// board (CR-W13-164, CR-W13-169).
package enum StreamFreshness: Sendable, Equatable {
    /// A response was applied in full, so the stored position is the server's latest answer, and the homeserver still
    /// answers: the account runtime shows `offline` as soon as the path goes or the coordinator finds the homeserver
    /// unreachable (CR-W13-169), so `live` never outlasts the connection.
    case live
    /// Not yet current, since this commit: an engine run over a loaded store has not applied its first response yet,
    /// or the units of a response after a gap in ownership or wakefulness are being applied.
    case catchingUp(since: CommitSeq)
    /// No satisfied path, or no answer from the homeserver while the path is up (ES 1.3.7). A homeserver that answers
    /// with errors is not offline: that is `SyncHealth.serverTrouble`.
    case offline
    /// No batch has ever been committed for this account.
    case neverLoaded
}

/// The engine's health as the account's health surfaces show it (DC 6.3 failure table).
package enum SyncHealth: Sendable, Equatable {
    /// The server's answers are read: the run's latest `/sync` answer was a document the engine could index.
    case healthy
    /// The homeserver answers, but with errors: three consecutive `/sync` attempts met a 5xx, a rate limit or a 4xx
    /// with no narrower meaning (a proxy's 404 or 405). Server trouble, never offline: any HTTP answer proves the
    /// homeserver reachable (ES 1.3.7), and whether a request reaches it at all is the coordinator's connectivity,
    /// which counts every request of the homeserver (CR-W13-169).
    case serverTrouble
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
    /// The bootstrap job's standing changed (DC 6.5): the server left its snapshot request unanswered too long, or a
    /// snapshot was applied after that.
    func bootstrap(_ standing: SnapshotStanding)
}

/// How the bootstrap's room snapshots stand, as the room list tells the person (DC 6.5).
package enum SnapshotStanding: Sendable, Equatable {
    /// The snapshots are fetched as usual.
    case fetching
    /// The server left the snapshot request unanswered `BootstrapJob.slowServerLimit` times in a row: the job waits a
    /// long pause and asks again, for as long as it runs. The list works from the skeleton, the history sync and an
    /// opened room read the rooms' history, and the rooms' complete state and receipts wait for the answer.
    case serverSlow
}

/// Observers that keep no record of malformed items: the log line is their only trace.
extension SyncObserver {
    /// Ignored.
    package func malformedTimeline(_ items: MalformedTimelineItems, trace: TraceID) {}
}

/// Observers that do not show the bootstrap's standing: only the app's room list does.
extension SyncObserver {
    /// Ignored.
    package func bootstrap(_ standing: SnapshotStanding) {}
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
