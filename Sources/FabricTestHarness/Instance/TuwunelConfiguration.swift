internal import Foundation

/// The `tuwunel.toml` of one server, rendered from its `ServerConfiguration` (ES 1.13.1).
///
/// The base keys keep tests fast and quiet: cheap password hashing, a small database thread pool (about 36
/// threads instead of about 1,000), no federation, no background checks, and `client_sync_timeout_min = 0`
/// because tuwunel otherwise clamps `timeout=0` up to 5,000 ms.
///
/// They also make one server safe to share between the tenants of many tests (`ServerFarm`), whose requests all come
/// from 127.0.0.1 and whose timers run on the wall clock while tests advance manual ones: the per-IP throttles of the
/// OAuth and rendezvous endpoints are off or out of reach, so no tenant gets a 429 another tenant's traffic caused;
/// presence never turns idle or offline, typing never expires before its stop, and login and OpenID tokens never
/// expire within a process's life, so no outcome depends on how long a run took; and the refresh-token reuse grace
/// is written explicitly (never tuwunel's 15 s, which a slow run could cross). Configuration fields add keys after
/// the base ones; tables (`[global.well_known]`, `[[global.identity_provider]]`) come last because TOML scalars
/// cannot follow a table header.
package struct TuwunelConfiguration: Sendable, Equatable {
    /// The configuration being rendered.
    let configuration: ServerConfiguration
    /// The instance folder; the database lives in `<directory>/db`.
    let directory: URL
    /// The port to bind; `nil` asks tuwunel for an ephemeral one.
    let port: UInt16?
    /// The registration token users register with.
    let registrationToken: String
    /// The upstream provider of a legacy SSO variant, registered before start; `nil` for every other configuration.
    let identityProvider: IdentityProviderSettings?

    /// The configuration of a server of `configuration` in `directory`; a legacy SSO configuration also needs its
    /// `identityProvider`.
    init(
        configuration: ServerConfiguration, directory: URL, port: UInt16?, registrationToken: String,
        identityProvider: IdentityProviderSettings? = nil
    ) {
        self.configuration = configuration
        self.directory = directory
        self.port = port
        self.registrationToken = registrationToken
        self.identityProvider = identityProvider
    }

    /// The file the configuration is written to.
    var file: URL {
        directory.appending(path: "tuwunel.toml", directoryHint: .notDirectory)
    }

    /// The base URL the instance will answer on, known only when the port is.
    var baseURL: URL? {
        port.flatMap { URL(string: "http://127.0.0.1:\($0)") }
    }

    /// The configuration text.
    func rendered() throws(HarnessFailure) -> String {
        let lines = baseLines + (try variantLines()) + (try tableLines())
        return lines.joined(separator: "\n") + "\n"
    }

    /// The keys every instance has.
    private var baseLines: [String] {
        [
            "[global]",
            "server_name = \(Self.string(configuration.serverName))",
            "database_path = \(Self.string(directory.appending(path: "db").path()))",
            "address = [\"127.0.0.1\"]",
            "port = \(port.map(String.init) ?? "0")",
            "allow_registration = true",
            "registration_token = \(Self.string(registrationToken))",
            "allow_federation = false",
            // Test servers use numeric loopback hosts. Never depend on the Mac's DNS configuration.
            #"dns_servers = ["127.0.0.1"]"#,
            "allow_encryption = true",
            "allow_legacy_media = \(configuration.media == .legacyReadsAllowed)",
            "create_admin_room = \(configuration.adminRoom == .created)",
            "grant_admin_to_first_user = true",
            "admin_room_notices = false",
            "startup_netburst = false",
            "media_startup_check = false",
            "rocksdb_direct_io = false",
            "client_sync_timeout_min = 0",
            "argon2_m_cost = 8",
            "argon2_t_cost = 1",
            "db_pool_workers = 4",
            "db_pool_max_workers = 8",
            "rocksdb_parallelism_threads = 2",
            "trusted_servers = []",
            "log = \"warn,tuwunel_router::serve=info\"",
            "log_colors = false",
            "oidc_rc_per_second = 0",
            "oidc_rc_burst_count = 0",
            "rendezvous_rc_per_second = \(Self.unreachableRate)",
            "rendezvous_rc_burst_count = \(Self.unreachableRate)",
            "presence_idle_timeout_s = \(Self.beyondAnyProcess)",
            "presence_offline_timeout_s = \(Self.beyondAnyProcess)",
            "typing_client_timeout_min_s = \(Self.beyondAnyProcess)",
            "typing_client_timeout_max_s = \(Self.beyondAnyProcess)",
            "login_token_ttl = \(Self.loginTokenLifetimeMs)",
            "openid_token_ttl = \(Self.beyondAnyProcess)",
        ]
    }

    /// A lifetime in seconds that no test process reaches: one year.
    static let beyondAnyProcess = 31_536_000

    /// tuwunel's `login_token_ttl` (milliseconds), the lifetime of a token `POST /login/get_token` issues: one year, so
    /// no test reaches a real expiry.
    package static let loginTokenLifetimeMs = Int64(beyondAnyProcess) * 1000

    /// A per-second refill and burst so large that the tenants of one process, all on one IP, never drain it.
    static let unreachableRate = 1_000_000

    /// tuwunel's `refresh_token_reuse_grace` (seconds) where the configuration names no token policy: a replayed refresh
    /// token whose successor was never used is answered with a fresh access token for a day, the spec's "the old refresh
    /// token remains valid until the new one is used" and longer than any process, so a retried refresh never depends on
    /// how long the run took.
    static let defaultReuseGrace = 86_400

    /// The scalar keys of the variant's optional behaviours.
    private func variantLines() throws(HarnessFailure) -> [String] {
        oauthLines + tokenLines + turnLines + (try mediaLines()) + previewLines + bundlingLines + appserviceLines + guestLines
            + tokenlessLines + presenceLines
    }

    /// Presence, when switched off.
    private var presenceLines: [String] {
        switch configuration.presence {
        case .kept: []
        case .switchedOff: ["allow_local_presence = false", "allow_incoming_presence = false", "allow_outgoing_presence = false"]
        }
    }

    /// Guest registration.
    private var guestLines: [String] {
        switch configuration.guests {
        case .refused: []
        case .allowed, .allowedWithOperator: ["allow_guest_registration = true"]
        }
    }

    /// The token-less reads (EI T6).
    private var tokenlessLines: [String] {
        switch configuration.tokenlessReads {
        case .serverDefaults: []
        case .allowed: ["allow_public_room_directory_without_auth = true"]
        case .profilesNeedAToken: ["require_auth_for_profile_requests = true"]
        }
    }

    /// The folder tuwunel reads application service registrations from.
    var appserviceDirectory: URL {
        directory.appending(path: "appservices", directoryHint: .isDirectory)
    }

    /// `appservice_dir`, when the variant registers a bridge.
    private var appserviceLines: [String] {
        switch configuration.appservice {
        case .none: []
        case .registered: ["appservice_dir = \(Self.string(appserviceDirectory.path(percentEncoded: false)))"]
        }
    }

    /// The files written beside the configuration: the registration YAML of a registered bridge.
    var files: [ConfigurationFile] {
        switch configuration.appservice {
        case .none:
            []
        case .registered(let registration):
            [ConfigurationFile(location: appserviceDirectory.appending(path: "\(registration.id).yaml", directoryHint: .notDirectory), text: registration.yaml)]
        }
    }

    /// Native OAuth, and the password login a stand-in single sign-on server may leave out.
    private var oauthLines: [String] {
        let native: [String] =
            switch configuration.oauth {
            case .disabled, .brokered: []
            case .native: ["oidc_native_auth = true"]
            }
        switch configuration.sso {
        case .standIn(let sso) where sso.password == .notOffered:
            return native + ["login_with_password = false"]
        case .none, .upstream, .standIn:
            return native
        }
    }

    /// Token lifetimes.
    private var tokenLines: [String] {
        switch configuration.tokens {
        case .serverDefaults:
            ["refresh_token_reuse_grace = \(Self.defaultReuseGrace)"]
        case .shortLived(let access, let refresh, let grace, let expired):
            [
                "access_token_ttl = \(Self.seconds(access))",
                "refresh_token_ttl = \(Self.seconds(refresh))",
                "refresh_token_reuse_grace = \(Self.seconds(grace))",
                "refresh_token_hard_logout = \(expired == .hardLogout)",
            ]
        }
    }

    private var turnLines: [String] {
        switch configuration.turn {
        case .none:
            []
        case .configured(let ttl):
            [
                "turn_uris = [\"turn:127.0.0.1:3478?transport=udp\", \"stun:127.0.0.1:3478?transport=udp\"]",
                "turn_secret = \"fabric-test-turn-secret\"",
                "turn_ttl = \(Self.seconds(ttl))",
            ]
        }
    }

    /// Refuses `configuration` when tuwunel would refuse to start with it, before a start spends a slot, a run folder
    /// or a launch on it.
    static func checkStartable(_ configuration: ServerConfiguration) throws(HarnessFailure) {
        _ = try mediaLines(for: configuration.media)
        switch (configuration.sso, configuration.oauth) {
        case (.standIn(let sso), _) where sso.providers.isEmpty:
            throw .invalidVariant(reason: "a stand-in single sign-on server needs at least one provider")
        case (.standIn, _) where configuration.listening != .reserved:
            throw .invalidVariant(reason: "stand-in single sign-on names tuwunel's own callback URL; use Listening.reserved")
        case (.none, .brokered), (.upstream, .brokered):
            throw .invalidVariant(reason: "a brokered OAuth server needs the stand-in single sign-on to broker to")
        default:
            break
        }
    }

    /// Media limits.
    private func mediaLines() throws(HarnessFailure) -> [String] {
        try Self.mediaLines(for: configuration.media)
    }

    /// The lines of `media`. tuwunel refuses to start with a request limit below 10 MiB (federation needs room), so
    /// a smaller one is refused here with a clear reason instead of a server that exits while it starts.
    private static func mediaLines(for media: MediaPolicy) throws(HarnessFailure) -> [String] {
        switch media {
        case .serverDefaults:
            return []
        case .uploadLimit(let bytes):
            guard bytes >= Self.minimumRequestSize else {
                throw .invalidVariant(reason: "tuwunel needs max_request_size of at least \(Self.minimumRequestSize) bytes, got \(bytes)")
            }
            return ["max_request_size = \(bytes)"]
        case .createRateLimited:
            return ["media_rc_create_per_second = 1", "media_rc_create_burst_count = 1"]
        case .legacyReadsAllowed:
            return []
        }
    }

    /// URL previews.
    private var previewLines: [String] {
        switch configuration.previews {
        case .disabled:
            []
        case .localFixtures:
            ["ip_range_denylist = []", "url_preview_domain_explicit_allowlist = [\"127.0.0.1\"]"]
        }
    }

    /// Relation bundling.
    private var bundlingLines: [String] {
        switch configuration.bundling {
        case .serverDefaults:
            []
        case .editsAndReferences:
            ["bundle_edit_relations = true", "bundle_reference_relations = true"]
        }
    }

    /// The tables, after every scalar key.
    private func tableLines() throws(HarnessFailure) -> [String] {
        try wellKnownLines() + (try identityProviderLines())
    }

    /// `[global.well_known]`, which native OAuth requires.
    private func wellKnownLines() throws(HarnessFailure) -> [String] {
        switch configuration.oauth {
        case .disabled:
            return []
        case .native, .brokered:
            guard let client = baseURL else {
                throw .invalidVariant(reason: "tuwunel's OAuth server needs its URL before start; use Listening.reserved")
            }
            return ["", "[global.well_known]", "client = \(Self.string(client.absoluteString))"]
        }
    }

    /// The upstream identity provider of a legacy SSO configuration. The brand is `appleoidc` because tuwunel's
    /// userinfo endpoint answers only tokens of devices an upstream provider authenticated (`is_oidc_device`,
    /// tuwunel 1.9.3), never a native account's, and for that brand the broker reads the identity from the signed
    /// ID token instead, as it does for Apple; `name` keeps the provider shown as tuwunel.
    private func identityProviderLines() throws(HarnessFailure) -> [String] {
        switch configuration.sso {
        case .none:
            return []
        case .standIn(let sso):
            guard let base = baseURL else {
                throw .invalidVariant(reason: "stand-in single sign-on needs tuwunel's URL before start; use Listening.reserved")
            }
            return sso.providers.enumerated().flatMap { index, settings in
                let provider = settings.provider
                let callback = base.appending(path: "/_matrix/client/unstable/login/sso/callback/\(provider.clientID)")
                return [
                    "", "[[global.identity_provider]]", "brand = \(Self.string(provider.brand))", "name = \(Self.string(provider.name))",
                    "client_id = \(Self.string(provider.clientID))", "client_secret = \(Self.string(provider.clientSecret))",
                    "issuer_url = \(Self.string(settings.issuer.absoluteString))", "callback_url = \(Self.string(callback.absoluteString))",
                    "default = \(index == 0)",
                ]
            }
        case .upstream(let issuer):
            guard let provider = identityProvider, provider.issuer == issuer else {
                throw .invalidVariant(reason: "legacy SSO needs its client registered with the upstream before start")
            }
            return [
                "", "[[global.identity_provider]]", "brand = \"appleoidc\"", "name = \"tuwunel\"",
                "client_id = \(Self.string(provider.clientID))", "client_secret = \"fabric-test-upstream-secret\"",
                "issuer_url = \(Self.string(issuer.absoluteString))",
                "callback_url = \(Self.string(provider.callback.absoluteString))",
            ]
        }
    }

    /// The smallest `max_request_size` tuwunel accepts: 10 MiB.
    private static let minimumRequestSize = 10 * 1024 * 1024

    /// A TOML basic string.
    private static func string(_ text: String) -> String {
        let escaped = text.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    /// Whole seconds of a duration, at least one second so a short test lifetime never becomes `0`, which
    /// tuwunel reads as "no expiry".
    private static func seconds(_ duration: Duration) -> Int {
        max(1, Int(duration.components.seconds))
    }
}
