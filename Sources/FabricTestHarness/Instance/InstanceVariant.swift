package import Foundation

/// Which tuwunel a test needs: the server name and the optional behaviours ES 1.13.1 lists.
///
/// Every field is an enum with a `serverDefaults`-style first case, so a test that needs nothing special writes
/// `InstanceVariant()` and one that needs short-lived tokens changes exactly that field. Fields map to
/// configuration keys in `TuwunelConfiguration`; invalid combinations (an OAuth server whose URL is not known
/// before it starts) are refused there with `HarnessFailure.invalidVariant`.
package struct InstanceVariant: Sendable, Equatable {
    /// The folder under the run directory that collects this instance (`<run>/<suite>/<n>`).
    package var suite: String
    /// The server name, `fabric.test` unless a test needs several servers.
    package var serverName: String
    /// Whether the admin room exists; admin status needs it.
    package var adminRoom: AdminRoom
    /// How the listening port is chosen.
    package var listening: Listening
    /// Whether the server speaks its native OAuth login.
    package var oauth: OAuthSupport
    /// Whether the server brokers to an upstream identity provider.
    package var sso: SSOSupport
    /// Access and refresh token lifetimes.
    package var tokens: TokenPolicy
    /// TURN configuration.
    package var turn: TurnSupport
    /// Media limits.
    package var media: MediaPolicy
    /// URL preview configuration.
    package var previews: PreviewSupport
    /// Whether edits and references arrive bundled in their targets.
    package var bundling: RelationBundling
    /// Where the starting database comes from.
    package var database: DatabaseSource
    /// The application service the server loads, if any.
    package var appservice: AppserviceSupport
    /// Whether the server registers guests.
    package var guests: GuestAccounts
    /// Whether the reads that need no token are answered without one (EI T6).
    package var tokenlessReads: TokenlessReads

    /// A variant; every parameter defaults to the plain server.
    package init(
        suite: String = "harness",
        serverName: String = "fabric.test",
        adminRoom: AdminRoom = .created,
        listening: Listening = .ephemeral,
        oauth: OAuthSupport = .disabled,
        sso: SSOSupport = .none,
        tokens: TokenPolicy = .serverDefaults,
        turn: TurnSupport = .none,
        media: MediaPolicy = .serverDefaults,
        previews: PreviewSupport = .disabled,
        bundling: RelationBundling = .serverDefaults,
        database: DatabaseSource = .freshTemplate,
        appservice: AppserviceSupport = .none,
        guests: GuestAccounts = .refused,
        tokenlessReads: TokenlessReads = .serverDefaults
    ) {
        self.suite = suite
        self.serverName = serverName
        self.adminRoom = adminRoom
        self.listening = listening
        self.oauth = oauth
        self.sso = sso
        self.tokens = tokens
        self.turn = turn
        self.media = media
        self.previews = previews
        self.bundling = bundling
        self.database = database
        self.appservice = appservice
        self.guests = guests
        self.tokenlessReads = tokenlessReads
    }

    /// The identity of the template database this variant starts from: only the server name and the admin
    /// room are written into a fresh database, everything else is configuration.
    package var templateKey: String {
        let name = serverName.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" ? String($0) : "_" }.joined()
        return "\(name)-\(adminRoom == .created ? "admin" : "noadmin")"
    }
}

/// Whether tuwunel creates its admin room (`create_admin_room`).
package enum AdminRoom: Sendable, Equatable {
    /// The room exists and the first registered user becomes admin.
    case created
    /// No admin room; no user is admin.
    case absent
}

/// How the listening port is chosen.
package enum Listening: Sendable, Equatable {
    /// tuwunel binds port 0 and the harness reads the port from its listening line.
    case ephemeral
    /// The harness reserves a port first and passes it, for variants that must know their URL before start.
    case reserved
}

/// Native OAuth (`oidc_native_auth`).
package enum OAuthSupport: Sendable, Equatable {
    /// No OAuth server.
    case disabled
    /// The built-in OAuth server with its well-known client URL; needs `Listening.reserved`.
    case native
}

/// Single sign-on through an upstream provider.
package enum SSOSupport: Sendable, Equatable {
    /// No identity provider.
    case none
    /// One provider: another tuwunel instance with `OAuthSupport.native`, at this base URL. The instance registers
    /// its client there and relays the upstream's callback to itself (`SSOBroker`), so the upstream must be running.
    case upstream(issuer: URL)
}

/// Token lifetimes (`access_token_ttl` and the refresh settings).
package enum TokenPolicy: Sendable, Equatable {
    /// tuwunel's own defaults.
    case serverDefaults
    /// Short access tokens with refresh.
    case shortLived(access: Duration, refresh: Duration, grace: Duration, expiredRefresh: ExpiredRefreshOutcome)
}

/// What an expired refresh token does to the session.
package enum ExpiredRefreshOutcome: Sendable, Equatable {
    /// `soft_logout: true`: the device may log in again keeping its keys.
    case softLogout
    /// The device is logged out hard (`refresh_token_hard_logout`).
    case hardLogout
}

/// TURN servers.
package enum TurnSupport: Sendable, Equatable {
    /// None configured.
    case none
    /// One valid TURN URI, one STUN URI, a shared secret and this credential lifetime.
    case configured(ttl: Duration)
}

/// Media limits.
package enum MediaPolicy: Sendable, Equatable {
    /// tuwunel's defaults.
    case serverDefaults
    /// Requests above this many bytes are refused (`max_request_size`).
    case uploadLimit(bytes: Int)
    /// One media creation per second with no burst, so a second creation gets a real 429.
    case createRateLimited
    /// The legacy unauthenticated media reads (`/_matrix/media/v3/download`) answer too (`allow_legacy_media`), as a
    /// server before v1.11 serves them: the reads a guest uses on a server advertising less than v1.12 (ES 1.2.7).
    case legacyReadsAllowed
}

/// URL previews.
package enum PreviewSupport: Sendable, Equatable {
    /// Previews off.
    case disabled
    /// Previews allowed for `127.0.0.1` pages (the fixture HTTP server).
    case localFixtures
}

/// Bundled relations.
package enum RelationBundling: Sendable, Equatable {
    /// tuwunel's defaults (nothing bundled).
    case serverDefaults
    /// Edits and references are bundled in their targets.
    case editsAndReferences
}

/// Guest registration (`allow_guest_registration`, `guest_access.md`).
package enum GuestAccounts: Sendable, Equatable {
    /// tuwunel's default: a guest registration is refused with `M_GUEST_ACCESS_FORBIDDEN`.
    case refused
    /// Guests are registered.
    case allowed
    /// Guests are registered, and the instance's admin (`TuwunelInstance.admin()`, the admin room's first user) acts as
    /// the operator: its token runs the upgrade emulation's `reset_password` (EI T8) and its admin-room commands
    /// (`users force-leave-room`, the leave a compliant server writes in the guest's name, EI T6). Needs the admin room.
    case allowedWithOperator
}

/// Whether tuwunel answers the reads that declare no security without a token (EI T6).
package enum TokenlessReads: Sendable, Equatable {
    /// tuwunel's defaults: `GET /publicRooms` refused with 401 `M_MISSING_TOKEN`, profiles answered.
    case serverDefaults
    /// The directory is answered without a token too (`allow_public_room_directory_without_auth`).
    case allowed
    /// Profile reads need a token (`require_auth_for_profile_requests`).
    case profilesNeedAToken
}

/// The database a fresh instance starts from.
package enum DatabaseSource: Sendable, Equatable {
    /// An APFS clone of the run's template for this variant's server name and admin room.
    case freshTemplate
    /// An APFS clone of a prebuilt database folder (a cached large-account template).
    case prebuilt(URL)
}
