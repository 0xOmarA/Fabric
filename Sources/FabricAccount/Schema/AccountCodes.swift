package import FabricStore

// Persisted codes of module `account` (EI 1.5). Codes are append-only: a later build adds codes and never
// renumbers, and a reader that meets a code it does not know reports `corruptRow`.

/// `credentials.auth_api`: which authentication API issued the stored tokens (EI 1.9, 1.10).
package enum AuthAPI: Int64, PersistedCode, CaseIterable, Sendable {
    /// The legacy `/login` API: `refresh_token` only when the server issued one, no OAuth session.
    case legacy = 1
    /// The OAuth 2.0 API: `oauth_session` holds the issuer, client and endpoints.
    case oauth = 2
}

/// `credentials.refresh_state`: whether a refresh request with this generation's refresh token may have
/// reached the server (EI 1.10).
package enum RefreshState: Int64, PersistedCode, CaseIterable, Sendable {
    /// No refresh is in flight.
    case idle = 1
    /// A refresh request may have reached the server; the next owner replays it before anything else.
    case inFlight = 2
}

/// `device_bootstrap.item`: one item of the device bootstrap checklist (EI 1.12).
package enum BootstrapItem: Int64, PersistedCode, CaseIterable, Sendable {
    /// Device keys uploaded and read back from the own `/keys/query`.
    case deviceKeysPublished = 1
    /// The identity gate confirmed in this boot session.
    case identityGateConfirmed = 2
    /// Own identity verified, bootstrapped silently, or verification deferred by the user.
    case crossSigningReady = 3
    /// Backup trusted and enabled, or declined by the user.
    case backupDecided = 4
    /// Old devices of retired stores offered for removal.
    case retiredSessionsOffered = 5
    /// The headless role registered (reported by PN).
    case agentRegistered = 6
    /// Notification permission decided (reported by PN).
    case notificationPermission = 7
    /// Every verified pin of another user signed by the current user-signing key, or its refusal recorded (EI 1.12;
    /// PLAN W12.5). Production's evaluation seeds it in a store from before it existed, and it is re-checked after it is
    /// done.
    case heldVerificationsSigned = 8
}

/// `device_bootstrap.state`: where one checklist item stands (EI 1.12).
package enum BootstrapState: Int64, PersistedCode, CaseIterable, Sendable {
    /// Not done; retried on every acquisition and after every login.
    case pending = 1
    /// Done.
    case done = 2
    /// Explicitly declined by the user; never retried.
    case declined = 3
}
