package import FabricAPI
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
    /// The server refused the refresh token, which was forgotten (`refresh_token` is NULL): nothing is refreshed, and
    /// the session ends as `refreshTokenExpired` at the access token's first rejection, in whichever process owns the
    /// account then (EI 1.10). Account module version 4.
    case refused = 3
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

/// `credentials.access`: the `TokenAccess` of the stored token (EI 1.36). Unlike the other codes of this module, a code
/// this build does not know is not corruption: it reads as a guest's, the smaller list, so a newer build's access never
/// widens what the token may do here.
package enum TokenAccessCode {
    /// The code of `member`, the column's default.
    package static let member: Int64 = 1
    /// The code of `guest`.
    package static let guest: Int64 = 2

    /// The stored code of `access`.
    package static func code(of access: TokenAccess) -> Int64 {
        switch access {
        case .member: member
        case .guest: guest
        }
    }

    /// The access a stored code names: `member` for its code, `guest` for every other.
    package static func access(of code: Int64) -> TokenAccess {
        code == member ? .member : .guest
    }
}

/// `identity_binding.gate_basis`: what the identity gate was last confirmed with (EI 1.7, 1.36).
package enum GateBasis: Int64, PersistedCode, CaseIterable, Sendable {
    /// The server's rollback marker, read back by `e2ee.confirmIdentity` (the column's default).
    case serverMarker = 1
    /// Local evidence only: a guest's gate, which has no account data to hold a marker.
    case localEvidence = 2
}

/// `guest_upgrade.step`: how far an upgrade attempt got (EI 1.36).
package enum GuestUpgradeStepCode: Int64, PersistedCode, CaseIterable, Sendable {
    /// Committed before the attempt's first `/register` request.
    case requested = 1
    /// The upgraded token is committed with access `member`.
    case credentialsCommitted = 2
    /// The server answered for the same user on another device, named in `device_id`.
    case answeredOnAnotherDevice = 3
}

/// `identity_session.unhashed`: whether the user agreed to clear-text lookups at the identity server, which a server
/// whose `/hash_details` offers only `none` needs before any lookup (owner decision 8, EI 1.37). Kept per account and
/// identity server; a new server starts without it.
package enum UnhashedLookupConsent: Int64, PersistedCode, CaseIterable, Sendable {
    /// The user has not agreed: nothing is sent in clear text.
    case notGiven = 1
    /// The user agreed ("Send Addresses Without Hashing?", Continue).
    case given = 2
}
