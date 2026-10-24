internal import Foundation

/// The `tuwunel.toml` of one instance, rendered from its variant (ES 1.13.1).
///
/// The base keys keep tests fast and quiet: cheap password hashing, a small database thread pool (about 36
/// threads instead of about 1,000), no federation, no background checks, and `client_sync_timeout_min = 0`
/// because tuwunel otherwise clamps `timeout=0` up to 5,000 ms. Variant fields add keys after the base ones;
/// tables (`[global.well_known]`, `[[global.identity_provider]]`) come last because TOML scalars cannot follow
/// a table header.
struct TuwunelConfiguration: Sendable, Equatable {
    /// The variant being configured.
    let variant: InstanceVariant
    /// The instance folder; the database lives in `<directory>/db`.
    let directory: URL
    /// The port to bind; `nil` asks tuwunel for an ephemeral one.
    let port: UInt16?
    /// The registration token users register with.
    let registrationToken: String
    /// The upstream provider of a legacy SSO variant, registered before start; `nil` for every other variant.
    let identityProvider: IdentityProviderSettings?
    /// The address the server tells clients to use (`[global.well_known] client`, which native OAuth's issuer
    /// follows).
    let advertised: AdvertisedAddress

    /// The configuration of `variant` in `directory`; a legacy SSO variant also needs its `identityProvider`, and a
    /// server behind a sweep's proxy advertises the proxy.
    init(
        variant: InstanceVariant, directory: URL, port: UInt16?, registrationToken: String,
        identityProvider: IdentityProviderSettings? = nil, advertised: AdvertisedAddress = .ownAddress
    ) {
        self.variant = variant
        self.directory = directory
        self.port = port
        self.registrationToken = registrationToken
        self.identityProvider = identityProvider
        self.advertised = advertised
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
            "server_name = \(Self.string(variant.serverName))",
            "database_path = \(Self.string(directory.appending(path: "db").path()))",
            "address = [\"127.0.0.1\"]",
            "port = \(port.map(String.init) ?? "0")",
            "allow_registration = true",
            "registration_token = \(Self.string(registrationToken))",
            "allow_federation = false",
            "allow_encryption = true",
            "allow_legacy_media = \(variant.media == .legacyReadsAllowed)",
            "create_admin_room = \(variant.adminRoom == .created)",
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
        ]
    }

    /// The scalar keys of the variant's optional behaviours.
    private func variantLines() throws(HarnessFailure) -> [String] {
        oauthLines + tokenLines + turnLines + (try mediaLines()) + previewLines + bundlingLines + appserviceLines + guestLines
            + tokenlessLines
    }

    /// Guest registration.
    private var guestLines: [String] {
        switch variant.guests {
        case .refused: []
        case .allowed, .allowedWithOperator: ["allow_guest_registration = true"]
        }
    }

    /// The token-less reads (EI T6).
    private var tokenlessLines: [String] {
        switch variant.tokenlessReads {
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
        switch variant.appservice {
        case .none: []
        case .registered: ["appservice_dir = \(Self.string(appserviceDirectory.path(percentEncoded: false)))"]
        }
    }

    /// The files written beside the configuration: the registration YAML of a registered bridge.
    var files: [ConfigurationFile] {
        switch variant.appservice {
        case .none:
            []
        case .registered(let registration):
            [ConfigurationFile(location: appserviceDirectory.appending(path: "\(registration.id).yaml", directoryHint: .notDirectory), text: registration.yaml)]
        }
    }

    /// Native OAuth.
    private var oauthLines: [String] {
        switch variant.oauth {
        case .disabled: []
        case .native: ["oidc_native_auth = true"]
        }
    }

    /// Token lifetimes.
    private var tokenLines: [String] {
        switch variant.tokens {
        case .serverDefaults:
            []
        case .shortLived(let access, let refresh, let grace, let expired):
            [
                "access_token_ttl = \(Self.seconds(access))",
                "refresh_token_ttl = \(Self.seconds(refresh))",
                "refresh_token_reuse_grace = \(Self.seconds(grace))",
                "refresh_token_hard_logout = \(expired == .hardLogout)",
            ]
        }
    }

    /// TURN servers.
    private var turnLines: [String] {
        switch variant.turn {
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

    /// Media limits. tuwunel refuses to start with a request limit below 10 MiB (federation needs room), so a
    /// smaller one is refused here with a clear reason instead of a ten second startup timeout.
    private func mediaLines() throws(HarnessFailure) -> [String] {
        switch variant.media {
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
        switch variant.previews {
        case .disabled:
            []
        case .localFixtures:
            ["ip_range_denylist = []", "url_preview_domain_explicit_allowlist = [\"127.0.0.1\"]"]
        }
    }

    /// Relation bundling.
    private var bundlingLines: [String] {
        switch variant.bundling {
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
        switch variant.oauth {
        case .disabled:
            return []
        case .native:
            let client: URL
            switch advertised {
            case .ownAddress:
                guard let baseURL else {
                    throw .invalidVariant(reason: "native OAuth needs its URL before start; use Listening.reserved")
                }
                client = baseURL
            case .proxy(let url):
                client = url
            }
            return ["", "[global.well_known]", "client = \(Self.string(client.absoluteString))"]
        }
    }

    /// The upstream identity provider of a legacy SSO variant. The brand is `appleoidc` because tuwunel's
    /// userinfo endpoint answers only tokens of devices an upstream provider authenticated (`is_oidc_device`,
    /// tuwunel 1.9.3), never a native account's, and for that brand the broker reads the identity from the signed
    /// ID token instead, as it does for Apple; `name` keeps the provider shown as tuwunel.
    private func identityProviderLines() throws(HarnessFailure) -> [String] {
        switch variant.sso {
        case .none:
            return []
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

/// The address a server tells its clients (`[global.well_known] client`).
enum AdvertisedAddress: Sendable, Equatable {
    /// Its own listening address.
    case ownAddress
    /// The fault-matrix sweep's proxy in front of it (`ProfileSweep`), so clients that follow the server's metadata
    /// (well-known discovery, the OAuth issuer's endpoints) stay behind the profile.
    case proxy(URL)
}
