internal import FabricJSON


/// Whether a homeserver may be asked for a guest or a guest's upgrade (EI 1.9, 1.36; S12, S14).
///
/// Both use the legacy registration API, which an OAuth 2.0 aware client must not use when the server offers
/// `m.login.sso` with `oauth_aware_preferred: true` (S14), and both need v1.2 or later: the version whose list the guest
/// profile follows and whose `whoami` reports `is_guest` (S12).
///
/// ```swift
/// let offered = profile.offersGuestAccounts      // SignInOptions.guest
/// ```
extension HomeserverProfile {
    /// Whether the legacy registration API may be used and the server advertises v1.2 or later.
    package var offersGuestAccounts: Bool {
        allowsLegacyRegistration && versions.advertises(atLeast: GuestSignIn.minimumVersion)
    }

    /// Whether the legacy registration API may be used: legacy flows are listed and none of them prefers OAuth.
    package var allowsLegacyRegistration: Bool {
        switch auth {
        case .legacy(let flows): !flows.prefersOAuth
        case .oauth(_, .flows(let flows)): !flows.prefersOAuth
        case .oauth(_, .none): false
        }
    }
}

extension LoginFlows {
    /// Whether the server's `m.login.sso` flow sets `oauth_aware_preferred: true` (v1.18, S14).
    package var prefersOAuth: Bool {
        flow(of: .sso)?.extensions[GuestSignIn.oauthAwarePreferred] == .bool(true)
    }
}

/// The constants of guest sign-in.
package enum GuestSignIn {
    /// v1.2, the floor of guest accounts (EI 1.36).
    package static let minimumVersion = MatrixVersion(major: 1, minor: 2)
    /// `oauth_aware_preferred`.
    static let oauthAwarePreferred: JSONKey = "oauth_aware_preferred"
}
