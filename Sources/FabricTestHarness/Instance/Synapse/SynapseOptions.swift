package import Foundation

/// The homeserver implementation a test runs against: tuwunel, or Synapse (the server a company deployment most
/// likely runs). A test that holds for both takes it as an argument, so each server is a case of the same test:
///
/// ```swift
/// @Test(arguments: HomeserverKind.allCases)
/// func sendReachesNio(on server: HomeserverKind) async throws { ... }
/// ```
package enum HomeserverKind: String, CaseIterable, Sendable, Hashable, CustomStringConvertible {
    /// tuwunel, `.tools/bin/tuwunel` (`TuwunelInstance`).
    case tuwunel
    /// Synapse, `.tools/synapse/venv` (`SynapseInstance`, scripts/install-synapse.sh).
    case synapse

    /// The name in test results.
    package var description: String {
        rawValue
    }
}

/// How a `SynapseInstance` is configured. Every default is what the harness needs for tests that must not be slowed
/// or throttled; the cases that differ name the setting of a real deployment a test wants to meet.
package struct SynapseOptions: Sendable, Hashable {
    /// The server name, the part after `:` of every user ID.
    package var serverName: String
    /// Whether presence is on.
    package var presence: SynapsePresence
    /// Whether the rate limits are raised out of the way or Synapse's own.
    package var rateLimits: SynapseRateLimits
    /// Whether anyone may register, and how.
    package var registration: SynapseRegistration
    /// Whether `m.login.password` is offered.
    package var passwordSignIn: SynapsePasswordSignIn
    /// The lifetimes of access and refresh tokens.
    package var tokens: SynapseTokens
    /// The largest upload, in bytes; Synapse's default (50 MiB) when `nil`.
    package var maxUploadBytes: Int?
    /// Whether guests may register.
    package var guests: SynapseGuests
    /// The OpenID Connect provider Synapse offers single sign-on through, if any.
    package var identityProvider: OIDCProvider?
    /// Redirect URL prefixes Synapse sends the login token to without its "Continue to your account" confirmation page
    /// (`sso.client_whitelist`).
    package var ssoClientWhitelist: [String]
    /// Whether the server-notices room is configured (`server_notices`).
    package var serverNotices: SynapseServerNotices
    /// Who may list rooms in the public room directory.
    package var roomPublication: SynapseRoomPublication
    /// The database the server starts from.
    package var database: SynapseDatabase
    /// Where the server keeps its data: SQLite in the instance's folder, the tests' default, or a PostgreSQL server of
    /// the instance's own (`SynapsePostgres`), as production runs Synapse.
    package var storage: SynapseStorage

    /// Options; every default is the test default.
    package init(
        serverName: String = "synapse.test", presence: SynapsePresence = .enabled, rateLimits: SynapseRateLimits = .raised,
        registration: SynapseRegistration = .tokenRequired, passwordSignIn: SynapsePasswordSignIn = .offered,
        tokens: SynapseTokens = .serverDefaults, maxUploadBytes: Int? = nil, guests: SynapseGuests = .refused,
        identityProvider: OIDCProvider? = nil, ssoClientWhitelist: [String] = [], serverNotices: SynapseServerNotices = .absent,
        roomPublication: SynapseRoomPublication = .anyone, database: SynapseDatabase = .template, storage: SynapseStorage = .sqlite
    ) {
        self.serverName = serverName
        self.presence = presence
        self.rateLimits = rateLimits
        self.registration = registration
        self.passwordSignIn = passwordSignIn
        self.tokens = tokens
        self.maxUploadBytes = maxUploadBytes
        self.guests = guests
        self.identityProvider = identityProvider
        self.ssoClientWhitelist = ssoClientWhitelist
        self.serverNotices = serverNotices
        self.roomPublication = roomPublication
        self.database = database
        self.storage = storage
    }

    /// The options of a shared Synapse for `configuration`, the tuwunel configuration a farm tenant asks for: what
    /// Synapse can honour is carried over, and a configuration that asks for something only tuwunel's harness offers
    /// (its admin room commands aside, which `TestTenant.operatorCommand` refuses on Synapse) is refused, so a test
    /// never runs against a Synapse that silently lacks what the test set up.
    package init(sharing configuration: ServerConfiguration) throws(HarnessFailure) {
        var options = SynapseOptions(serverName: configuration.serverName)
        let refuse = { (what: String) -> HarnessFailure in .invalidVariant(reason: "the Synapse harness does not offer \(what)") }
        guard configuration.oauth == .disabled else { throw refuse("tuwunel's OAuth server (see SynapseOptions.identityProvider)") }
        guard configuration.sso == .none else { throw refuse("tuwunel's legacy SSO broker (see SynapseOptions.identityProvider)") }
        guard configuration.turn == .none else { throw refuse("TURN") }
        guard configuration.previews == .disabled else { throw refuse("URL previews of local fixtures") }
        guard configuration.bundling == .serverDefaults else { throw refuse("a choice of relation bundling") }
        guard configuration.appservice == .none else { throw refuse("appservices") }
        guard configuration.tokenlessReads == .serverDefaults else { throw refuse("tokenless reads") }
        guard configuration.database == .freshTemplate else { throw refuse("a prebuilt database") }
        switch configuration.tokens {
        case .serverDefaults: break
        case .shortLived: throw refuse("tuwunel's short-lived token policy (see SynapseOptions.tokens)")
        }
        switch configuration.media {
        case .serverDefaults: break
        case .uploadLimit(let bytes): options.maxUploadBytes = bytes
        case .createRateLimited, .legacyReadsAllowed: throw refuse("\(configuration.media)")
        }
        switch configuration.guests {
        case .refused: break
        case .allowed, .allowedWithOperator: options.guests = .allowed
        }
        switch configuration.presence {
        case .kept: options.presence = .enabled
        case .switchedOff: options.presence = .disabled
        }
        self = options
    }
}

/// Whether Synapse keeps presence (`presence.enabled`).
package enum SynapsePresence: Sendable, Hashable {
    /// On, Synapse's default.
    case enabled
    /// Off, as many large deployments run it: `/sync` carries no presence and `PUT /presence` is accepted and dropped.
    case disabled
}

/// Synapse's request rate limits.
package enum SynapseRateLimits: Sendable, Hashable {
    /// Every `rc_*` limit raised far beyond what a test sends, so no test is throttled.
    case raised
    /// Synapse's own limits (for example ten messages in a burst, then one every five seconds), answered with 429,
    /// `M_LIMIT_EXCEEDED`, `retry_after_ms` and a `Retry-After` header.
    case synapseDefaults
}

/// Who may register through `/register`. The harness's own users come through the shared secret whatever this is.
package enum SynapseRegistration: Sendable, Hashable {
    /// With a registration token (`m.login.registration_token`), as the tuwunel servers of the tests: the instance's
    /// `registrationToken`.
    case tokenRequired
    /// Closed, as a company server runs: `/register` answers 403.
    case disabled
}

/// Whether Synapse offers password sign-in.
package enum SynapsePasswordSignIn: Sendable, Hashable {
    /// `m.login.password` is offered.
    case offered
    /// Only single sign-on (`password_config.enabled: false`), as a server whose users sign in through their company.
    case refused
}

/// The lifetimes of the tokens Synapse issues.
package enum SynapseTokens: Sendable, Hashable {
    /// Synapse's defaults: a client that asks for a refresh token gets an access token valid for five minutes.
    case serverDefaults
    /// Refreshable access tokens valid for `access`, refresh tokens for `refresh` (no limit when `nil`).
    case refreshable(access: Duration, refresh: Duration?)
}

/// Whether guests may register.
package enum SynapseGuests: Sendable, Hashable {
    /// No guest access, Synapse's default.
    case refused
    /// `allow_guest_access: true`.
    case allowed
}

/// The database a Synapse starts from; either is cloned into the instance's folder, never used in place.
package enum SynapseDatabase: Sendable, Hashable {
    /// The empty template of the server name (`SynapseTemplateStore`): only its operator exists.
    case template
    /// A folder holding `db/` (`homeserver.db` and the signing key of the options' server name) and `operator.json`
    /// (`TemplateManifest`), such as a seeded large account (`SynapseLargeAccount`).
    case prebuilt(URL)
}

/// Where a Synapse keeps its data.
package enum SynapseStorage: Sendable, Hashable {
    /// SQLite in the instance's folder: one connection, so the server's transactions queue on it.
    case sqlite
    /// A PostgreSQL server of the instance's own (`SynapsePostgres`), started and stopped with it.
    case postgres
}

/// Who may list a room in Synapse's public room directory (`room_list_publication_rules`).
package enum SynapseRoomPublication: Sendable, Hashable {
    /// Any member allowed to change the room's directory visibility, as on tuwunel: the tests' default, so a test of
    /// the directory finds the rooms it listed.
    case anyone
    /// Synapse's default: nobody. `createRoom` with `visibility: public` answers 200 and leaves the room unlisted, and
    /// `PUT /directory/list/room/{roomId}` answers 403 `Not allowed to publish room`.
    case synapseDefault
}

/// Whether Synapse has a server-notices user and room.
package enum SynapseServerNotices: Sendable, Hashable {
    /// No server notices, Synapse's default.
    case absent
    /// `server_notices` with the system user `@notices:<server>`; the admin API sends notices.
    case configured
}

/// An OpenID Connect provider for Synapse's single sign-on (`oidc_providers`), such as a local stand-in for Google.
///
/// Synapse fetches the provider's discovery document from `issuer` when `discovery` is `.discovered`, and otherwise
/// uses the endpoints named; in both cases it fetches the key set while it starts. A provider that is not answering yet
/// does not stop Synapse (1.165): it logs CRITICAL "Error while preloading OIDC provider" and answers the SSO redirect
/// 503 until a later fetch of the metadata succeeds, so a test starts its stand-in first. It accepts an `http` issuer because the harness turns off the checks of the discovered
/// metadata (`skip_verification`), which also lets a loopback stand-in leave out what a real provider must publish.
/// The provider's callback is `SynapseInstance.oidcCallbackURL`, the redirect URI the stand-in must accept.
package struct OIDCProvider: Sendable, Hashable {
    /// The provider's ID (`idp_id`): the `{idpId}` of `/login/sso/redirect/{idpId}`, prefixed `oidc-` by Synapse.
    package var id: String
    /// The name `/login` shows (`idp_name`).
    package var name: String
    /// The brand `/login` names (`idp_brand`), such as `google`; none when `nil`.
    package var brand: String?
    /// The issuer.
    package var issuer: URL
    /// The client ID Synapse is registered with at the provider.
    package var clientID: String
    /// The client secret, sent with `client_secret_basic`.
    package var clientSecret: String
    /// The scopes Synapse asks for.
    package var scopes: [String]
    /// Where Synapse finds the provider's endpoints.
    package var discovery: OIDCDiscovery
    /// The claim that identifies a user at the provider (`subject_claim`); `sub` for Google.
    package var subjectClaim: String
    /// The Jinja template that makes a Matrix localpart from the provider's user (`localpart_template`), for example
    /// `{{ user.email.split('@')[0] }}`.
    package var localpartTemplate: String
    /// The Jinja template of the display name (`display_name_template`); none when `nil`.
    package var displayNameTemplate: String?
    /// Whether a provider user whose localpart is already taken signs in as that existing user
    /// (`allow_existing_users`) instead of being refused.
    package var linksExistingUsers: Bool

    /// A provider; the defaults are Google's: its scopes, its `sub` claim, discovery from the issuer.
    package init(
        id: String = "google", name: String = "Google", brand: String? = "google", issuer: URL, clientID: String,
        clientSecret: String, scopes: [String] = ["openid", "profile", "email"], discovery: OIDCDiscovery = .discovered,
        subjectClaim: String = "sub", localpartTemplate: String = "{{ user.email.split('@')[0] }}",
        displayNameTemplate: String? = "{{ user.name }}", linksExistingUsers: Bool = false
    ) {
        self.id = id
        self.name = name
        self.brand = brand
        self.issuer = issuer
        self.clientID = clientID
        self.clientSecret = clientSecret
        self.scopes = scopes
        self.discovery = discovery
        self.subjectClaim = subjectClaim
        self.localpartTemplate = localpartTemplate
        self.displayNameTemplate = displayNameTemplate
        self.linksExistingUsers = linksExistingUsers
    }
}

/// Where Synapse finds an OpenID Connect provider's endpoints.
package enum OIDCDiscovery: Sendable, Hashable {
    /// From `<issuer>/.well-known/openid-configuration`.
    case discovered
    /// From the configuration: the authorization, token, user info and key set endpoints.
    case explicit(authorization: URL, token: URL, userInfo: URL, keys: URL)
}
