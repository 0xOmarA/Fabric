internal import FabricJSON
internal import Foundation

/// The files one Synapse start reads: `homeserver.yaml` and its logging configuration, both written into the instance's
/// folder.
///
/// The configuration is rendered as JSON, which is YAML, so no value needs YAML quoting. What it sets beyond
/// `SynapseOptions`: one client listener on loopback with no federation resource (`federation_domain_whitelist: []`
/// and no trusted key servers, so Synapse never reaches out), SQLite in the instance's folder, no statistics report,
/// no metrics, no URL previews, and secrets of the instance's own. Synapse logs at INFO to standard error, which the
/// harness keeps as `synapse.log` and watches for `Synapse now listening on TCP port`.
struct SynapseConfiguration: Sendable {
    /// What the instance is configured with.
    let options: SynapseOptions
    /// The run folder: configuration, `db/` (the database and the signing key), `media/` and the log.
    let directory: URL
    /// The port of the client listener.
    let port: UInt16
    /// The server's own address, `http://127.0.0.1:<port>`.
    let baseURL: URL
    /// The shared secret users are registered with (`/_synapse/admin/v1/register`).
    let sharedSecret: String
    /// The socket folder of the instance's PostgreSQL server under `SynapseStorage.postgres`; `nil` for SQLite.
    var postgresSocket: URL? = nil

    /// The configuration file.
    var file: URL {
        directory.appending(path: "homeserver.yaml", directoryHint: .notDirectory)
    }

    /// The logging configuration.
    var logConfigurationFile: URL {
        directory.appending(path: "log.yaml", directoryHint: .notDirectory)
    }

    /// The folder holding the database and the signing key, cloned from the template.
    var databaseDirectory: URL {
        directory.appending(path: "db", directoryHint: .isDirectory)
    }

    /// The limit every `rc_*` setting gets under `SynapseRateLimits.raised`: far beyond what a test sends.
    private static let raisedLimit: JSONValue = ["per_second": 100_000, "burst_count": 100_000]

    /// The rate-limit settings Synapse 1.165 reads, each raised under `SynapseRateLimits.raised`.
    private static let rateLimitSettings: [(String, JSONValue)] = [
        ("rc_message", raisedLimit),
        ("rc_registration", raisedLimit),
        ("rc_registration_token_validity", raisedLimit),
        ("rc_login", ["address": raisedLimit, "account": raisedLimit, "failed_attempts": raisedLimit]),
        ("rc_admin_redaction", raisedLimit),
        ("rc_joins", ["local": raisedLimit, "remote": raisedLimit]),
        ("rc_joins_per_room", raisedLimit),
        ("rc_3pid_validation", raisedLimit),
        ("rc_invites", ["per_room": raisedLimit, "per_user": raisedLimit, "per_issuer": raisedLimit]),
        ("rc_third_party_invite", raisedLimit),
        ("rc_media_create", raisedLimit),
        ("rc_presence", ["per_user": raisedLimit]),
        ("rc_delayed_event_mgmt", raisedLimit),
        ("rc_reports", raisedLimit),
        ("rc_room_creation", raisedLimit),
        ("rc_send_knock", raisedLimit),
        ("rc_user_directory", raisedLimit),
    ]

    /// The configuration file's text.
    func rendered() -> String {
        var settings: [(String, JSONValue)] = [
            ("server_name", .string(options.serverName)),
            ("public_baseurl", .string("\(baseURL.absoluteString)/")),
            ("pid_file", .string(path(directory.appending(path: "homeserver.pid")))),
            (
                "listeners",
                [
                    [
                        "port": .number(JSONNumber(Int(port))), "bind_addresses": ["127.0.0.1"], "type": "http", "tls": false,
                        "x_forwarded": false, "resources": [["names": ["client"], "compress": false]],
                    ]
                ]
            ),
            ("database", database),
            ("log_config", .string(path(logConfigurationFile))),
            ("media_store_path", .string(path(directory.appending(path: "media", directoryHint: .isDirectory)))),
            ("signing_key_path", .string(path(databaseDirectory.appending(path: "signing.key")))),
            ("registration_shared_secret", .string(sharedSecret)),
            ("macaroon_secret_key", .string(UUID().uuidString)),
            ("form_secret", .string(UUID().uuidString)),
            ("report_stats", false),
            ("enable_metrics", false),
            ("trusted_key_servers", []),
            ("suppress_key_server_warning", true),
            ("federation_domain_whitelist", []),
            ("url_preview_enabled", false),
            ("presence", ["enabled": .bool(options.presence == .enabled)]),
            // Synapse gives a /sync request the answer it gave the same request (user, device, since, filter,
            // timeout) in the last two minutes when that answer moved the token. The tests' listeners ask the same
            // `since` with `timeout=0` more than once in one long poll and must see what arrived in between; on a
            // shared server the token moves with every other test's writes, so a cached answer without news would hide
            // the news. Fabric's own requests always carry the last `next_batch`, so the cache never changes what it
            // is served, and switching it off changes nothing a test checks of Fabric.
            ("caches", ["sync_response_cache_duration": "0"]),
            ("allow_guest_access", .bool(options.guests == .allowed)),
        ]
        switch options.registration {
        case .tokenRequired:
            settings += [
                ("enable_registration", true), ("registration_requires_token", true),
                ("enable_registration_without_verification", true),
            ]
        case .disabled:
            settings.append(("enable_registration", false))
        }
        if options.passwordSignIn == .refused {
            settings.append(("password_config", ["enabled": false]))
        }
        if case .refreshable(let access, let refresh) = options.tokens {
            settings.append(("refreshable_access_token_lifetime", .string("\(access.wholeMilliseconds)ms")))
            if let refresh {
                settings.append(("refresh_token_lifetime", .string("\(refresh.wholeMilliseconds)ms")))
            }
        }
        if let bytes = options.maxUploadBytes {
            settings.append(("max_upload_size", .string("\(bytes)")))
        }
        switch options.roomPublication {
        case .anyone: settings.append(("room_list_publication_rules", [["action": "allow"]]))
        case .synapseDefault: break
        }
        if options.rateLimits == .raised {
            settings += Self.rateLimitSettings
        }
        if let provider = options.identityProvider {
            settings.append(("oidc_providers", [Self.provider(provider)]))
        }
        if !options.ssoClientWhitelist.isEmpty {
            settings.append(("sso", ["client_whitelist": .array(options.ssoClientWhitelist.map { .string($0) })]))
        }
        if options.serverNotices == .configured {
            settings.append(
                (
                    "server_notices",
                    ["system_mxid_localpart": "notices", "system_mxid_display_name": "Server Notices", "room_name": "Server Notices"]
                ))
        }
        let document = JSONValue.object(JSONObject(members: settings.map { JSONObject.Member(key: JSONKey($0.0), value: $0.1) }))
        return String(decoding: document.encoded(), as: UTF8.self) + "\n"
    }

    /// The `oidc_providers` entry of `provider`.
    private static func provider(_ provider: OIDCProvider) -> JSONValue {
        var mapping: [(String, JSONValue)] = [
            ("subject_claim", .string(provider.subjectClaim)), ("localpart_template", .string(provider.localpartTemplate)),
        ]
        if let template = provider.displayNameTemplate {
            mapping.append(("display_name_template", .string(template)))
        }
        var entry: [(String, JSONValue)] = [
            ("idp_id", .string(provider.id)),
            ("idp_name", .string(provider.name)),
            ("issuer", .string(provider.issuer.absoluteString)),
            ("client_id", .string(provider.clientID)),
            ("client_secret", .string(provider.clientSecret)),
            ("scopes", .array(provider.scopes.map { .string($0) })),
            ("skip_verification", true),
            ("allow_existing_users", .bool(provider.linksExistingUsers)),
            ("user_mapping_provider", ["config": .object(JSONObject(members: mapping.map { .init(key: JSONKey($0.0), value: $0.1) }))]),
        ]
        if let brand = provider.brand {
            entry.append(("idp_brand", .string(brand)))
        }
        switch provider.discovery {
        case .discovered:
            entry.append(("discover", true))
        case .explicit(let authorization, let token, let userInfo, let keys):
            entry += [
                ("discover", false), ("authorization_endpoint", .string(authorization.absoluteString)),
                ("token_endpoint", .string(token.absoluteString)), ("userinfo_endpoint", .string(userInfo.absoluteString)),
                ("jwks_uri", .string(keys.absoluteString)),
            ]
        }
        return .object(JSONObject(members: entry.map { .init(key: JSONKey($0.0), value: $0.1) }))
    }

    /// The logging configuration's text: INFO and above to standard error, without the SQL statement log.
    static let loggingText = """
        {"version": 1,
         "formatters": {"precise": {"format": "%(asctime)s - %(name)s - %(lineno)d - %(levelname)s - %(request)s - %(message)s"}},
         "handlers": {"console": {"class": "logging.StreamHandler", "formatter": "precise", "stream": "ext://sys.stderr"}},
         "loggers": {"synapse.storage.SQL": {"level": "WARNING"}, "twisted": {"level": "WARNING"}},
         "root": {"level": "INFO", "handlers": ["console"]},
         "disable_existing_loggers": false}

        """

    /// The `database` setting: SQLite in the instance's folder, or the instance's PostgreSQL server on its socket.
    private var database: JSONValue {
        guard let socket = postgresSocket else {
            return ["name": "sqlite3", "args": ["database": .string(path(databaseDirectory.appending(path: "homeserver.db")))]]
        }
        let host = path(socket)
        return [
            "name": "psycopg2",
            "args": [
                "user": .string(SynapsePostgres.user), "dbname": .string(SynapsePostgres.database),
                "host": .string(host.count > 1 && host.hasSuffix("/") ? String(host.dropLast()) : host), "cp_min": 5, "cp_max": 10,
            ],
        ]
    }

    /// The path of `url` as Synapse reads it.
    private func path(_ url: URL) -> String {
        url.path(percentEncoded: false)
    }
}
