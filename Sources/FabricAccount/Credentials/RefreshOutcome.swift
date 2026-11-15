package import FabricAPI
package import FabricStore

/// The result of a refresh attempt (EI 1.10).
///
/// EI 1.10 sketches the transient case as `retryLater(FailureClass)`; it carries the whole `NetworkFailure`
/// here, because the coordinator's `CredentialRecovery.retryLater` returns that failure to the caller's policy
/// (ES 1.3.7) and the class alone would lose it.
package enum RefreshOutcome: Sendable, Equatable {
    /// A newer generation exists or was just committed; requests use it.
    case refreshed(CredentialGeneration)
    /// The server answered definitively (confirmed by `whoami` where EI 1.10 asks for it); the account moved to
    /// the stage of the end, and every byte of the store is kept.
    case ended(SessionEnd)
    /// The attempt failed transiently with this failure, or the refresh token cannot be used now; the session is
    /// unchanged (C58) and the caller's policy retries later.
    case retryLater(NetworkFailure)
    /// This process no longer owns the account (its writer was fenced or it is yielding); the next owner
    /// refreshes, and a rejected request waits for the generation that owner commits.
    case ownershipLost

    /// What the coordinator does with a rejected request after this outcome (ES 1.3.7).
    package var recovery: CredentialRecovery {
        switch self {
        case .refreshed(let generation): .retry(with: generation)
        case .ended(.softLoggedOut): .softLoggedOut
        case .ended(.deviceRevoked): .deviceRevoked
        case .retryLater(let failure): .retryLater(failure)
        case .ownershipLost: .waitForOwner
        }
    }
}

/// What `TokenRefresher.prepareForRequests()` did.
package enum RefreshPreparation: Sendable, Equatable {
    /// Nothing needed: no refresh in flight and the token not known to be expired.
    case unchanged
    /// A replay or a refresh of an expired token ran with this outcome.
    case attempted(RefreshOutcome)
}

/// What `TokenRefresher.refreshIfExpired(_:)` found before a request carried the stored token.
package enum ExpiryCheck: Sendable, Equatable {
    /// The token read is not known to be expired (or is no longer the stored one): send with what the caller reads.
    case usable
    /// It was past its lifetime; a refresh ran (or the pause after a failed one answered) with this outcome.
    case attempted(RefreshOutcome)
}

/// What `TokenRefresher.refreshIfDue()` did.
package enum ProactiveAttempt: Sendable, Equatable {
    /// The token is not due (or cannot be refreshed); nothing was sent.
    case notDue
    /// A refresh ran with this outcome.
    case attempted(RefreshOutcome)
}

/// Where the stored token stands on the homeserver-clock estimate.
package enum TokenPhase: Sendable, Equatable {
    /// No schedule, or no `Date` seen yet in this process: only a rejection refreshes it.
    case unscheduled
    /// Due after `remaining` more homeserver time.
    case notYetDue(remaining: Duration)
    /// Past half the lifetime.
    case due
    /// Past the whole lifetime.
    case expired
}

/// How a yield's wait for the refresh in flight ended.
package enum InFlightFinish: Sendable, Equatable {
    /// No refresh was running.
    case nothingInFlight
    /// The refresh ended (committed, or failed without a commit) within the limit.
    case settled
    /// The limit passed; the refresh was cancelled and the next owner replays it.
    case abandoned
}

/// A session the server ended definitively (EI 1.10 step 5, 1.11). Neither case deletes anything.
package enum SessionEnd: Sendable, Equatable {
    /// Re-authenticate as the same user and device; the store, the Olm account and the sync position stay.
    case softLoggedOut(SoftLogoutCause)
    /// The server destroyed the device; the store is retired read-only and byte-identical.
    case deviceRevoked(RevocationEvidence)

    /// The registry stage the account moves to.
    var stage: AccountStage {
        switch self {
        case .softLoggedOut(let cause): .softLoggedOut(cause)
        case .deviceRevoked(let evidence): .retired(.deviceRevoked(evidence))
        }
    }
}

/// Why a refresher could not start.
package enum RefresherStartFailure: Error, Sendable, Equatable {
    /// The store could not be read.
    case store(StoreFailure)
    /// The store holds no credentials (its creation has not finished).
    case noCredentials
}
