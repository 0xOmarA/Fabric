internal import FabricCore
internal import FabricStore

/// One unit of work the engine starts for one intent, run by `StepRunner` in a child task.
struct StepPlan: Sendable {
    /// The row as the scheduling snapshot saw it; every write re-checks it inside its transaction.
    let header: IntentHeader
    /// The intent's registered kind.
    let kind: RegisteredKind
    /// What to do.
    let action: PlannedAction
    /// Failed local attempts of this intent in this process (storage trouble), for the local backoff.
    let localFailures: Int
}

/// What a plan does.
enum PlannedAction: Sendable, Equatable {
    /// Run the current local (ordinary) step.
    case local
    /// Run the current `.freezesRequest` step, then at once the remote step it prepared (backbone 4.4).
    case freezeThenRemote
    /// Run the current remote step; the origin decides whether a rebase kind may send its committed bytes.
    case remote(RemoteOrigin)
    /// Read back the current remote step's effect, then record it or retry (`verifyThenRetry`).
    case verify
    /// Check whether the store shows the effect an awaiting intent waits for.
    case checkObservation
    /// The observation deadline passed: read back the effect (backbone 4.4).
    case observationDeadline
}

/// Who prepared an intent's current remote step.
enum RemoteOrigin: Sendable, Hashable {
    /// A transaction of this engine moved the intent to the step and no request of it has been issued since,
    /// so its committed bytes have certainly not been sent.
    case preparedHere
    /// Anything else: a restart, a handover, an earlier attempt. A `.rebaseFrom` kind goes back to its rebase
    /// step instead of sending (backbone 4.4, attack R1-IC-07).
    case possiblyAttempted
}

/// What to do when a wait ends.
enum RetryAction: Sendable, Hashable {
    /// Run the current step.
    case runStep
    /// Read back the current remote step's effect first.
    case verifyStep
    /// Read back an awaited observation's effect.
    case readBackObservation
}

/// How a plan ended, reported to the engine's loop.
enum StepCompletion: Sendable, Equatable {
    /// The row moved to another step; when that step is remote, `origin` says who prepared it.
    case advanced(RemoteOrigin)
    /// The row now awaits observation.
    case awaitingObservation
    /// Retry the action after the delay.
    case retry(after: Duration, then: RetryAction)
    /// Storage trouble before anything committed: retry after the local backoff.
    case localRetry
    /// Wait for a satisfied path, then do the action.
    case waitForPath(then: RetryAction)
    /// Wait for a credential generation after `epoch`, then do the action.
    case waitForCredentials(after: CredentialEpoch, then: RetryAction)
    /// The intent settled.
    case settled(IntentOutcome)
    /// The store does not show the awaited effect yet.
    case notObserved
    /// The row changed under the plan (another step, a cancel, an edit, another build); nothing was written.
    case superseded
    /// The writer was fenced: this process no longer owns the store.
    case ownershipLost
}
