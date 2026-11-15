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
    /// The local attempt this plan is (storage trouble since the intent's last progress in this process, plus
    /// one), so a plan that hits storage trouble computes its own backoff from its kind's profile.
    let localAttempt: RetryAttempt
}

/// What a plan does.
enum PlannedAction: Sendable, Equatable {
    /// Run the current local (ordinary) step.
    case local
    /// Run the current `.freezesRequest` step, then at once the remote step it prepared (backbone 4.4).
    case freezeThenRemote
    /// Run the current remote step; the origin decides whether its committed bytes may be sent at once, or a
    /// rebase or a read-back comes first.
    case remote(RemoteOrigin)
    /// Read back the current remote step's effect, then record it or retry (`verifyThenRetry`).
    case verify
    /// Check whether the store shows the effect an awaiting intent waits for.
    case checkObservation
    /// The observation deadline passed: read back the effect (backbone 4.4).
    case observationDeadline

    /// What a plan that hit storage trouble does once its local backoff ends (`StepCompletion.localRetry`): a read-back
    /// reads back again, keeping the deadline that passed; anything else runs the current step, where a remote step's
    /// possibly attempted bytes rebase or read back first. An observation check's retry is the engine's own
    /// (`IntentEngine.retryCheck`) and ignores this.
    var localRetryAction: RetryAction {
        switch self {
        case .observationDeadline: .readBackObservation
        case .local, .freezeThenRemote, .remote, .verify, .checkObservation: .runStep
        }
    }
}

/// Who prepared an intent's current remote step.
enum RemoteOrigin: Sendable, Hashable {
    /// A transaction of this engine moved the intent to the step and no request of it has been issued since,
    /// so its committed bytes have certainly not been sent.
    case preparedHere
    /// Anything else: a restart, a handover, an earlier attempt, a reopened park. A `.rebaseFrom` kind goes
    /// back to its rebase step instead of sending (backbone 4.4, attack R1-IC-07), and a `.requiresVerification`
    /// step reads its effect back before sending again (backbone 4.4, 4.5).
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
    /// Storage trouble: nothing of the failed transaction committed; after this local backoff, computed from the
    /// plan's kind profile and local attempt, do the action (`PlannedAction.localRetryAction`).
    case localRetry(after: Duration, then: RetryAction)
    /// Wait for a satisfied path, then do the action.
    case waitForPath(then: RetryAction)
    /// A request failed for want of connectivity (`RetryDecision.waitForConnectivity`): on an unsatisfied path wait for
    /// it, then do the action; on a satisfied one (the server refuses or does not answer connections) do the action
    /// after this backoff, computed from the plan's kind profile and local attempt, as FabricNet waits for its own
    /// reads, so a server that refuses connections is never retried in a hot loop (backbone 4.6). The attempt is not
    /// counted toward the profile's give-up, so a message waiting for a reachable server never gives up.
    case waitForConnectivity(backoff: Duration, then: RetryAction)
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

    /// Who prepared the intent's current remote step once this completion is applied.
    ///
    /// Only `.advanced` reports a step a transaction of this engine just entered. Every other completion may
    /// follow a request of the current step (a response whose recording failed, a park after the request, a
    /// failure written as an attempt), so its committed bytes can no longer count as unsent and a
    /// `.rebaseFrom` kind must rebase before its next request (backbone 4.4, attacks R1-IC-07,
    /// R2-INTEGRITY-10).
    var remoteOrigin: RemoteOrigin {
        switch self {
        case .advanced(let origin): origin
        case .awaitingObservation, .retry, .localRetry, .waitForPath, .waitForConnectivity, .waitForCredentials, .settled,
            .notObserved,
            .superseded, .ownershipLost:
            .possiblyAttempted
        }
    }
}
