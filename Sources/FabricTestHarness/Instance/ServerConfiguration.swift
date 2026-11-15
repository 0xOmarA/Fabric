package import Foundation

/// What a tuwunel server is configured to be: every field of `InstanceVariant` except the run folder it is collected
/// in (ES 1.13.1).
///
/// The configuration is the key of a shared server: `ServerFarm` starts one server per distinct configuration per
/// test process, so two tests that ask for equal configurations share a server and two that differ in any field get
/// two. Every field is an enum whose first case is tuwunel as it ships (or the plain fixture), so a test that needs
/// nothing special writes `ServerConfiguration()` and one that needs guests changes exactly that field. Fields map to
/// keys in `TuwunelConfiguration`; invalid combinations (an OAuth server whose URL is not known before it starts) are
/// refused there with `HarnessFailure.invalidVariant`, and the fields no shared server can have are named by
/// `sharing`.
package struct ServerConfiguration: Sendable, Hashable {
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
    /// Whether the server keeps presence.
    package var presence: PresenceKeeping

    /// The plain server most tests share.
    package static let standard = ServerConfiguration()

    /// A configuration; every parameter defaults to the plain server.
    package init(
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
        tokenlessReads: TokenlessReads = .serverDefaults,
        presence: PresenceKeeping = .kept
    ) {
        self.presence = presence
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

    /// The identity of the template database this configuration starts from: only the server name and the admin
    /// room are written into a fresh database (with the operator account, `TemplateStore`), everything else is
    /// configuration.
    package var templateKey: String {
        let name = serverName.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" ? String($0) : "_" }.joined()
        return "\(name)-\(adminRoom == .created ? "admin" : "noadmin")"
    }

    /// Whether tenants of several tests may share one server of this configuration.
    ///
    /// Sharing is safe when every test sees only what its own users, rooms and names make (`TestTenant`). Two fields
    /// break that: a real media rate limit is a bucket whose state another test's uploads would change (the 429 shape
    /// test owns its server), and a prebuilt database holds accounts every test that starts from it would log in as.
    package var sharing: ConfigurationSharing {
        if media == .createRateLimited {
            return .exclusive(.realRateLimit)
        }
        if case .prebuilt = database {
            return .exclusive(.prebuiltAccounts)
        }
        return .shared
    }
}

/// Whether the server keeps presence.
package enum PresenceKeeping: Sendable, Hashable {
    /// Presence on, as the server ships.
    case kept
    /// Presence switched off, as many deployments run it: tuwunel then refuses every presence request with
    /// `M_FORBIDDEN` (`allow_local_presence`, `allow_incoming_presence` and `allow_outgoing_presence` false), Synapse
    /// accepts and drops every update and reports everyone offline (`presence.enabled: false`).
    case switchedOff
}

/// Whether a configuration may run as a shared server (`ServerConfiguration.sharing`).
package enum ConfigurationSharing: Sendable, Hashable {
    /// Tenants of any number of tests share one server.
    case shared
    /// Only a test that owns its server (`TuwunelInstance.start`) may run it, for this reason.
    case exclusive(ExclusiveReason)
}

/// Why a configuration cannot be shared.
package enum ExclusiveReason: Sendable, Hashable {
    /// `MediaPolicy.createRateLimited`: tuwunel's real token bucket, which every upload of every tenant would drain.
    case realRateLimit
    /// `DatabaseSource.prebuilt`: a seeded database whose accounts are fixed, so tests on one server would act as the
    /// same users.
    case prebuiltAccounts
}

/// Whether tuwunel creates its admin room (`create_admin_room`).
package enum AdminRoom: Sendable, Hashable {
    /// The room exists and the first registered user becomes admin.
    case created
    /// No admin room; no user is admin.
    case absent
}

/// How the listening port is chosen.
package enum Listening: Sendable, Hashable {
    /// tuwunel binds port 0 and the harness reads the port from its listening line.
    case ephemeral
    /// The harness reserves a port first and passes it, for variants that must know their URL before start.
    case reserved
}

/// tuwunel's OAuth 2.0 server (the Matrix OAuth 2.0 API: `auth_metadata`, client registration, authorisation, token).
package enum OAuthSupport: Sendable, Hashable {
    /// No OAuth server.
    case disabled
    /// The built-in OAuth server with its native login page (`oidc_native_auth`) and its well-known client URL; needs
    /// `Listening.reserved`.
    case native
    /// The OAuth server without a login page of its own: its authorisation sends the browser on to the default identity
    /// provider of `SSOSupport.standIn`, as a server whose OAuth server signs people in with Google does. Needs the
    /// stand-in single sign-on and `Listening.reserved`.
    case brokered
}

/// Single sign-on through an upstream provider.
package enum SSOSupport: Sendable, Hashable {
    /// No identity provider.
    case none
    /// One provider: another tuwunel instance with `OAuthSupport.native`, at this base URL. The instance registers
    /// its client there and relays the upstream's callback to itself (`SSOBroker`), so the upstream must be running.
    case upstream(issuer: URL)
    /// The providers of the stand-in OpenID Connect provider (`StandInIdentityProvider`), which must be running with
    /// their clients added (`StandInIdentityProvider.configuration`). tuwunel's callback names its own address, so this
    /// needs `Listening.reserved`.
    case standIn(StandInSSO)
}

/// Token lifetimes (`access_token_ttl` and the refresh settings).
package enum TokenPolicy: Sendable, Hashable {
    /// tuwunel's own defaults.
    case serverDefaults
    /// Short access tokens with refresh.
    case shortLived(access: Duration, refresh: Duration, grace: Duration, expiredRefresh: ExpiredRefreshOutcome)
}

/// What an expired refresh token does to the session.
package enum ExpiredRefreshOutcome: Sendable, Hashable {
    /// `soft_logout: true`: the device may log in again keeping its keys.
    case softLogout
    /// The device is logged out hard (`refresh_token_hard_logout`).
    case hardLogout
}

/// TURN servers.
package enum TurnSupport: Sendable, Hashable {
    /// None configured.
    case none
    /// One valid TURN URI, one STUN URI, a shared secret and this credential lifetime.
    case configured(ttl: Duration)
}

/// Media limits.
package enum MediaPolicy: Sendable, Hashable {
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
package enum PreviewSupport: Sendable, Hashable {
    /// Previews off.
    case disabled
    /// Previews allowed for `127.0.0.1` pages (the fixture HTTP server).
    case localFixtures
}

/// Bundled relations.
package enum RelationBundling: Sendable, Hashable {
    /// tuwunel's defaults (nothing bundled).
    case serverDefaults
    /// Edits and references are bundled in their targets.
    case editsAndReferences
}

/// Guest registration (`allow_guest_registration`, `guest_access.md`).
package enum GuestAccounts: Sendable, Hashable {
    /// tuwunel's default: a guest registration is refused with `M_GUEST_ACCESS_FORBIDDEN`.
    case refused
    /// Guests are registered.
    case allowed
    /// Guests are registered, and the server's operator (`TuwunelInstance.admin()`, `TestTenant.operatorAccount()`:
    /// the account every template registers first, so it is the admin room's admin) acts for the server: its token
    /// runs the upgrade emulation's `reset_password` (EI T8) and its admin-room commands (`users force-leave-room`,
    /// the leave a compliant server writes in the guest's name, EI T6). Needs the admin room.
    case allowedWithOperator
}

/// Whether tuwunel answers the reads that declare no security without a token (EI T6).
package enum TokenlessReads: Sendable, Hashable {
    /// tuwunel's defaults: `GET /publicRooms` refused with 401 `M_MISSING_TOKEN`, profiles answered.
    case serverDefaults
    /// The directory is answered without a token too (`allow_public_room_directory_without_auth`).
    case allowed
    /// Profile reads need a token (`require_auth_for_profile_requests`).
    case profilesNeedAToken
}

/// The database a fresh instance starts from.
package enum DatabaseSource: Sendable, Hashable {
    /// An APFS clone of the machine's cached template for this variant's server name and admin room (`TemplateStore`).
    case freshTemplate
    /// An APFS clone of a prebuilt database folder (a cached large-account template).
    case prebuilt(URL)
}
