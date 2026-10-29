package import FabricAPI
package import FabricAccount
package import FabricCore
package import FabricStore

/// What `SessionPresentation` is derived from: the registry stage, the credential read and the restriction, read
/// together for one account (ES 5.2 "Session facts").
nonisolated package struct SessionFacts: Sendable, Equatable {
    /// The registry stage.
    package let stage: AccountStage
    /// What the credential source answered.
    package let credentials: CredentialFact
    /// Whether the server restricted the account.
    package let restriction: RestrictionFact

    /// Facts from their parts.
    package init(stage: AccountStage, credentials: CredentialFact, restriction: RestrictionFact) {
        self.stage = stage
        self.credentials = credentials
        self.restriction = restriction
    }
}

/// The credential read as presentation needs it: whether a token is readable, never the token itself.
nonisolated package enum CredentialFact: Sendable, Equatable {
    /// A token is readable.
    case readable
    /// The token cannot be read now (C56).
    case unavailable(Unavailability)
    /// The credential source says the account's stage attaches no token.
    case notSignedIn(SignedOutReason)

    /// The fact of a credential read; the token is dropped here, so no token reaches a view model.
    package init(_ read: CredentialRead) {
        switch read {
        case .token: self = .readable
        case .unavailable(let reason): self = .unavailable(reason)
        case .notSignedIn(let reason): self = .notSignedIn(reason)
        }
    }
}

/// Whether the server restricted the account (`M_USER_LOCKED`, `M_USER_SUSPENDED`).
nonisolated package enum RestrictionFact: Sendable, Equatable {
    /// No restriction is known.
    case unrestricted
    /// The server answered with this restriction and the error's `error` text, which the locked views and the
    /// suspended card quote when it is there (DESIGN 3.20.5, 3.20.6).
    case restricted(AccountRestriction, reason: ServerMessage?)
}

/// What a session read found for one account.
nonisolated package enum SessionLookup: Sendable, Equatable {
    /// The account's facts.
    case registered(SessionFacts)
    /// The registry holds no row for the account: its logout finished, or it was never registered.
    case notRegistered
    /// The registry could not be read; the account is neither signed out nor removed because of it.
    case registryUnreadable(StoreUnavailability)
}

/// Where a session model reads its facts and learns that they may have changed (ES 1.4.2): the registry for the
/// stage, EI's credential source for the token, and reports of server restrictions.
///
/// Reads are async and off the main actor (the registry and the credential source are actors). The three change
/// streams carry no facts: after any element the model reads again, so a lost signal costs latency, never
/// correctness. The credential stream announces new generations and credentials that became readable again (the
/// Keychain unlocked), which is how a waiting `credentialsUnavailable` turns `active` without a commit; the
/// registry's changes arrive as `accountsChanged` among the process signals (backbone 2.5); the restriction stream
/// announces a restriction the process's requests found or proved lifted (CR-W12-72).
nonisolated package protocol SessionFactsSource: Sendable {
    /// The facts of `account` now.
    func lookup(_ account: AccountKey) async -> SessionLookup
    /// The credential changes of `account` after the call (subscribed before the first read).
    func credentialChanges(of account: AccountKey) -> TrackedStream<CredentialGeneration>
    /// The process's cross-process signals after the call; `accountsChanged` means the registry changed.
    func processSignals() -> TrackedStream<ProcessSignal>
    /// The restriction changes after the call, each naming the account whose restriction changed (subscribed before the
    /// first read).
    func restrictionChanges() -> TrackedStream<AccountKey>
}
