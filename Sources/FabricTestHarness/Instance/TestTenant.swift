package import FabricCore
internal import FabricJSON
package import Foundation

/// One test's share of a `ServerFarm` server (ES 1.13.1): the users it registers, the globally visible names it makes
/// and the operator commands it may run, kept apart from every other test on the same server.
///
/// Matrix delivers to a user only what concerns that user's rooms, account data, devices and to-device messages, so
/// tenants whose users and rooms are their own never see each other in a sync, a timeline, room state or a key query.
/// What remains global (aliases, the room directory, user directory searches, appservice namespaces) is kept apart by
/// names: every localpart a tenant registers and every name it makes carries the tenant's tag (`TenantNaming`), and a
/// test asserts on its own entries only, never on totals. Operator commands, which act server-wide, are refused when
/// they name a user or room the tenant neither registered nor claimed.
///
/// A new tenant costs nothing on the server: no request is sent until it registers its first user.
package actor TestTenant {
    /// The configuration of the server the tenant lives on.
    package nonisolated let configuration: ServerConfiguration
    /// The tenant's tag and the names built from it.
    package nonisolated let naming: TenantNaming
    /// The shared server.
    private nonisolated let server: FarmServer
    /// Raw requests to the server.
    private let http: HarnessHTTP
    /// How set-up calls are tried again when the server does not answer.
    private let retry: SetupRetry
    /// The users this tenant registered, in order.
    private var registered: [TestAccount] = []
    /// The users and rooms made outside `registerUser` that the test declared its own (`claim`).
    private var claimed: Set<String> = []
    /// Requests this tenant sent to the server.
    private var requestCount = 0
    /// The proxy hosts this tenant opened listeners on, each told the token of every user the tenant registers.
    private var proxyHosts: [ProxyHost] = []

    /// The address for this tenant, including a test's proxy when requested.
    package nonisolated let serverURL: URL

    /// A tenant on `server`. Only this tenant sends requests through `proxy`.
    init(server: FarmServer, naming: TenantNaming, retry: SetupRetry = .standard, proxy: URL? = nil) {
        self.server = server
        self.naming = naming
        self.retry = retry
        configuration = server.configuration
        serverURL = proxy ?? server.serverURL
        http = HarnessHTTP(baseURL: serverURL)
    }

    /// The server name of the configuration.
    package nonisolated var serverName: String {
        configuration.serverName
    }

    /// The implementation of the shared server.
    package nonisolated var homeserver: HomeserverKind {
        server.homeserver
    }

    /// The token users register with (a guest upgrade's emulated UIA stage asks for it too).
    package nonisolated var registrationToken: String {
        server.registrationToken
    }

    /// The users this tenant registered so far, in order.
    package var users: [TestAccount] {
        registered
    }

    /// How many requests this tenant sent to the server: the registrations' two UIA steps each, its raw requests and
    /// its operator commands, nothing for being created.
    package var requestsSent: Int {
        requestCount
    }

    /// Registers a user by raw two-step UIA with the server's registration token (never through FabricAPI); its
    /// localpart is `<prefix>-<tag>-<n>` (`TenantNaming.localpart`). A registration whose request never got an answer
    /// is begun again under the next free number (`SetupRetry`): a first try the server did complete leaves an unused
    /// account behind, never the same name twice.
    package func registerUser(prefix: String) async throws(HarnessFailure) -> TestAccount {
        let first = registered.count &+ 1
        let password = "pw-\(UUID().uuidString.lowercased())"
        let registrar = server.registrar
        let token = server.registrationToken
        let http = http
        let naming = naming
        let account = try await retry.run("POST /_matrix/client/v3/register") { attempt throws(HarnessFailure) in
            let localpart = naming.localpart(prefix: prefix, number: first &+ (attempt &- 1) &* SetupRetry.retryNumberStep)
            requestCount &+= 2
            return switch registrar {
            case .registrationToken:
                try await RawUIARegistration(http: http, registrationToken: token).register(localpart: localpart, password: password)
            case .sharedSecret(let secret):
                try await SharedSecretRegistration(http: http, sharedSecret: secret).register(localpart: localpart, password: password)
            }
        }
        registered.append(account)
        for host in proxyHosts {
            try await host.claim(tokens: [account.accessToken], forTenant: naming.tag)
        }
        return account
    }

    /// Opens this test's proxy listener in front of the server, on the test process's shared proxy host
    /// (`ProxyHost.shared()`), with delays on `clock`, long polls as `longPoll` says (on the listener's clock unless
    /// the test opts out) and a log of the last `logLimit` requests.
    ///
    /// The listener is the tenant's own: the host knows the tokens of the users the tenant registered and registers
    /// later (and learns those a login, registration or refresh through the listener issues), and answers a request
    /// through this listener that carries another tenant's token with 500, counted in `ProxyCounters.foreignToken`.
    /// Its long polls are virtual by default, so its `/sync` counts are the test's own whatever other tenants of the
    /// server do (`LongPollMode.virtual`). A test closes it with `FaultProxy.stop()`.
    package func proxy(
        clock: ProxyClock, longPoll: TenantLongPoll = .virtual, logLimit: Int = FaultProxy.defaultLogLimit
    ) async throws(HarnessFailure) -> FaultProxy {
        let host = try await ProxyHost.shared()
        if !proxyHosts.contains(where: { $0 === host }) {
            proxyHosts.append(host)
        }
        return try await host.open(
            upstream: serverURL, clock: clock, logLimit: logLimit,
            owner: .tenant(tag: naming.tag, tokens: registered.map(\.accessToken)), longPoll: longPoll.mode)
    }

    /// `base` made unique to this tenant (`TenantNaming.name`), for everything other tests on the server can see:
    /// alias localparts, public room names, display names searched in the user directory, appservice namespaces.
    package nonisolated func name(_ base: String) -> String {
        naming.name(base)
    }

    /// A raw request as `account`, or unauthenticated when `account` is `nil`.
    package func request(_ request: RawAdminRequest, as account: TestAccount?) async throws(HarnessFailure) -> RawJSONResponse {
        requestCount &+= 1
        return try await retry.send(request, bearer: account?.accessToken, through: http)
    }

    /// Declares `user` this tenant's although `registerUser` did not make it (a guest that Fabric or a peer
    /// registered), so operator commands may name it.
    package func claim(_ user: UserId) {
        claimed.insert(user.rawValue)
    }

    /// Declares `room` this tenant's (one of its users created it), so operator commands may name it.
    package func claim(_ room: RoomId) {
        claimed.insert(room.rawValue)
    }

    /// The server's operator, for what only an admin token does on the tenant's behalf (a guest upgrade's emulated
    /// `reset_password`, EI T8). A configuration without the admin room has no admin.
    package nonisolated func operatorAccount() throws(HarnessFailure) -> TestAccount {
        guard configuration.adminRoom == .created else {
            throw .invalidVariant(reason: "this configuration has no admin room, so no user is admin")
        }
        switch server.operatorAccount {
        case .registered(let account):
            return account
        case .unknown:
            throw .invalidVariant(reason: "a server started from a seeded database names no operator account")
        }
    }

    /// Runs `command` in the admin room as the operator: tuwunel executes admin-room messages that start with
    /// `!admin`. Every user and room it names must be the tenant's (registered or claimed), else it is refused with
    /// `HarnessFailure.outsideTenant` before anything is sent.
    package func operatorCommand(_ command: OperatorCommand) async throws(HarnessFailure) {
        guard server.homeserver == .tuwunel else {
            throw .invalidVariant(reason: "Synapse has no admin room; act as operatorAccount() through its admin API")
        }
        let owned = Set(registered.map(\.userID.rawValue)).union(claimed)
        if let foreign = command.subjects.first(where: { !owned.contains($0) }) {
            throw .outsideTenant(identifier: foreign)
        }
        let admin = try operatorAccount()
        let alias = "#admins:\(configuration.serverName)".addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        let path = "/_matrix/client/v3/directory/room/\(alias)"
        requestCount &+= 2
        let resolved = try await retry.send(RawAdminRequest(method: .get, path: path), bearer: admin.accessToken, through: http)
            .requiring(status: 200..<300, path: path)
        let room: String
        do {
            room = try resolved.document().root.decode(String.self, at: "room_id")
        } catch {
            throw .malformed(what: "the admin room's alias", reason: String(describing: error))
        }
        let encoded = room.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? room
        let body: JSONValue = ["msgtype": "m.text", "body": .string("!admin \(command.text)")]
        let sendPath = "/_matrix/client/v3/rooms/\(encoded)/send/m.room.message/op-\(UUID().uuidString)"
        _ = try await retry.send(RawAdminRequest(method: .put, path: sendPath, body: body), bearer: admin.accessToken, through: http)
            .requiring(status: 200..<300, path: sendPath)
    }

    /// The last lines of the shared server's log, attached to failing tests; other tenants' lines are among them,
    /// and the tenant's own carry its tag.
    package nonisolated func logTail(lines: Int) -> String {
        server.process.logTail(lines: lines)
    }
}

/// How the long polls of a tenant's listener end (`TestTenant.proxy(clock:longPoll:logLimit:)`).
///
/// A tenant's server is shared, so the server's own long polls are the exception a test must name: only
/// `LongPollMode.virtual` and `LongPollMode.realLongPoll(reason:)` exist here, never `LongPollMode.upstream`, whose
/// counts would hold only on a server no other test reaches.
package enum TenantLongPoll: Sendable, Equatable {
    /// On the listener's clock (`LongPollMode.virtual`): the default.
    case virtual
    /// The shared server's own (`LongPollMode.realLongPoll(reason:)`): the listener refuses its counters, and lint
    /// L24 allowlists every use.
    case realLongPoll(reason: String)

    /// The listener's mode.
    var mode: LongPollMode {
        switch self {
        case .virtual: .virtual
        case .realLongPoll(let reason): .realLongPoll(reason: reason)
        }
    }
}

/// The tag of one tenant and the names built from it.
///
/// The tag is the 8 lowercase hex digits of the FNV-1a hash of the test's ID (stable across runs, so a name in a log
/// leads back to its test) followed by the farm's ordinal of the tenant, which alone makes it unique in the process:
/// two tests with the same ID (the cases of a parameterised test) or hashes still get different tags. Servers are per
/// process, so uniqueness in the process is uniqueness on the server.
package struct TenantNaming: Sendable, Hashable {
    /// The tag, `<8 hex digits><ordinal>`: only `0-9a-f` and decimal digits, valid in every Matrix grammar.
    package let tag: String

    /// The naming of the `ordinal`-th tenant of a process, made for the test `test`.
    package init(test: String, ordinal: Int) {
        let hash = test.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        let hex = String(hash, radix: 16)
        tag = String(("00000000" + hex).suffix(8)) + String(ordinal)
    }

    /// The localpart of the tenant's `number`-th user: `prefix` in lowercase, every character outside the user ID
    /// grammar's `a-z 0-9 . _ = - / +` replaced by `_`, then the tag and the number.
    package func localpart(prefix: String, number: Int) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789._=-/+")
        let cleaned = String(prefix.lowercased().map { allowed.contains($0) ? $0 : "_" })
        return "\(cleaned)-\(tag)-\(number)"
    }

    /// `base` followed by `-` and the tag.
    package func name(_ base: String) -> String {
        "\(base)-\(tag)"
    }
}

/// An admin-room command a tenant may run (`TestTenant.operatorCommand`), with the users and rooms it acts on.
///
/// A command is a case, not free text, so what it touches is known before it is sent and can be checked against the
/// tenant's own users and rooms.
package enum OperatorCommand: Sendable, Equatable {
    /// `users force-leave-room`: the server writes `user`'s leave of `room` in the user's name, as a compliant server
    /// does when a guest loses access (EI T6).
    case forceLeaveRoom(user: UserId, room: RoomId)

    /// The command text after `!admin`.
    var text: String {
        switch self {
        case .forceLeaveRoom(let user, let room): "users force-leave-room \(user.rawValue) \(room.rawValue)"
        }
    }

    /// The identifiers the command acts on.
    var subjects: [String] {
        switch self {
        case .forceLeaveRoom(let user, let room): [user.rawValue, room.rawValue]
        }
    }
}
