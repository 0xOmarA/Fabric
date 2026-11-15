package import FabricAPI
package import FabricAccount
package import FabricCore

/// An account's session state as rendered, derived from EI's registry stage and credential read (ES 1.4.2).
///
/// Only `softLoggedOut`, `deviceRevoked` and `retired` reflect definitive statements (the server's, or EI's
/// custody verdict); every transient condition maps to `active` (with a connectivity banner elsewhere) or to
/// `credentialsUnavailable`, which offers no sign-in (C56, C99). No case deletes anything: removal is a separate
/// user action whose confirmation constructs the `DestructiveConsent` (backbone 5.4, C59).
///
/// The cases `signingIn`, `retired` and `unsupportedStage` extend the sketch of ES 1.4.2, which named only the
/// states of a signed-in account: a store still being created, a store retired for a reason other than the
/// server's revocation (copied, rolled back, key lost, missing, identity conflict, EI 1.7) and a stage written by
/// a newer build (backbone 3.8) each needed a rendering that is neither "active" nor "revoked".
nonisolated package enum SessionPresentation: Sendable, Equatable {
    /// Signed in; the token works or is being refreshed.
    case active
    /// Secrets cannot be read now (Keychain locked, interaction not allowed, the store holding them failed):
    /// a waiting state with no sign-in prompt; data untouched (C56, C99).
    case credentialsUnavailable(Unavailability)
    /// `soft_logout: true`, or a definitive refresh failure: re-authenticate as the same user and device, every
    /// sign-in method offered, store and keys kept (A5). The cause is the registry's, so the sentence can say why.
    case softLoggedOut(SoftLogoutCause)
    /// `M_USER_LOCKED` or `M_USER_SUSPENDED`; work parks, nothing is deleted.
    case restricted(AccountRestriction)
    /// The server destroyed the device: EI's `retired(.deviceRevoked)`. The store is kept read-only and
    /// byte-identical; "Sign in again" creates a new device whose store salvages the old inbound sessions (EI 1.11);
    /// removal only through the explicit flow.
    case deviceRevoked
    /// EI retired the store for another reason; like `deviceRevoked`, the store is kept for history and only the
    /// explicit flow removes it.
    case retired(RetirementReason)
    /// The logout journal is running (EI 1.11); local steps complete without the network.
    case signingOut(LogoutProgress)
    /// Login is still creating the store (EI 1.8).
    case signingIn(CreationStep)
    /// A newer build wrote a stage this build cannot read; this build leaves the account alone (backbone 3.8).
    case unsupportedStage

    /// The rendering of `facts`: the registry stage decides every state but `active`, whose credential read and
    /// restriction decide between `active`, `restricted` and `credentialsUnavailable`.
    package init(_ facts: SessionFacts) {
        switch facts.stage {
        case .creating(let step): self = .signingIn(step)
        case .softLoggedOut(let cause): self = .softLoggedOut(cause)
        case .retired(.deviceRevoked): self = .deviceRevoked
        case .retired(let reason): self = .retired(reason)
        case .loggingOut(let step): self = .signingOut(LogoutProgress(step: step))
        case .unknown: self = .unsupportedStage
        case .active: self = Self.signedIn(credentials: facts.credentials, restriction: facts.restriction)
        }
    }

    /// The rendering of a signed-in account. A `notSignedIn` read while the registry still says `active` is the two
    /// reads racing a stage change, which the next change notification settles; until then it waits without
    /// offering sign-in, because only a definitive stage may do that.
    private static func signedIn(credentials: CredentialFact, restriction: RestrictionFact) -> SessionPresentation {
        switch (credentials, restriction) {
        case (.readable, .restricted(let restriction, _)): .restricted(restriction)
        case (.readable, .unrestricted): .active
        case (.unavailable(let reason), _): .credentialsUnavailable(reason)
        case (.notSignedIn, _): .credentialsUnavailable(.interactionRequired)
        }
    }
}

/// How far the logout journal is (EI 1.11): its step, and whether the local part, which never waits for the
/// network, is done.
nonisolated package struct LogoutProgress: Sendable, Equatable {
    /// The journal step the registry holds.
    package let step: LogoutStep

    /// The progress at `step`.
    package init(step: LogoutStep) {
        self.step = step
    }

    /// Whether every local step is done and only the server logout remains.
    package var local: LocalLogout {
        switch step {
        case .stoppingOwners, .savingServerLogout, .wipingLocal: .inProgress
        case .serverLogout: .complete
        }
    }
}

/// Whether the local part of a logout is done.
nonisolated package enum LocalLogout: Sendable, Equatable {
    /// Owners are stopping or local data is being removed.
    case inProgress
    /// Local data is gone; the server logout runs from the pending-logout item.
    case complete
}
