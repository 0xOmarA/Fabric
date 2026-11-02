import FabricAPI
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestServer
import FabricTestTime
import Foundation
import Synchronization

/// A server a rule scenario of FakeServerModelInteropTests runs on: the in-process server model or a tuwunel tenant,
/// both reached in plain client-API requests, so one scenario yields comparable facts from each.
protocol RuleServer: Sendable {
    /// A new full user with a first device.
    func user(_ prefix: String) async throws -> RuleAccount
    /// A new guest.
    func guest() async throws -> RuleAccount
    /// A second device of `account`'s user: a password login.
    func login(_ account: RuleAccount) async throws -> RuleAccount
    /// Makes the guest `account` a full user while its token keeps working: the emulated in-place upgrade with the
    /// old token kept on the model, the operator's `reset_password` (EI T8) on tuwunel.
    func makeFull(_ guest: RuleAccount) async throws
    /// Sends `method` to `/_matrix/client/v3/<path>` as `account`, or without a token.
    func call(_ method: FabricAPI.HTTPMethod, _ path: String, query: [String: String], body: JSONValue?, as account: RuleAccount?)
        async throws -> RuleAnswer
    /// A connection an `InProcessPeer` of `account` sends through.
    func connection(for account: RuleAccount) -> any PeerConnection
    /// `base` made unique on the server: a username or name no other test of a shared server uses.
    func unique(_ base: String) -> String
    /// The `/sync` requests the server has received: the model's request log; 0 on tuwunel, whose arrivals the test
    /// cannot see.
    func syncsReceived() -> Int
    /// Returns once the server holds its `count`-th `/sync`: from the model's request log; at once on tuwunel.
    func awaitSync(count: Int) async
    /// Ends the requests the server still holds: the model shuts down, so a long poll no write answered fails at once
    /// instead of waiting for a clock nobody moves; nothing on tuwunel, whose long poll ends at its own `timeout`.
    func endHeldRequests()
}

extension RuleServer {
    /// `call` without a query.
    func call(_ method: FabricAPI.HTTPMethod, _ path: String, body: JSONValue? = nil, as account: RuleAccount?) async throws
        -> RuleAnswer
    {
        try await call(method, path, query: [:], body: body, as: account)
    }

    /// The `next_batch` of an initial `/sync` of `account`.
    func since(_ account: RuleAccount) async throws -> String {
        try await sync(account, since: nil).json.field("next_batch")?.textValue ?? ""
    }

    /// One `/sync` of `account` with `timeout=0`.
    func sync(_ account: RuleAccount, since: String?) async throws -> RuleAnswer {
        var query = ["timeout": "0"]
        query["since"] = since
        return try await call(.get, "sync", query: query, body: nil, as: account)
    }

    /// Writes global account data `org.fabric.wake` of `account` with `step` as its content: a write that makes the
    /// account's next incremental `/sync` non-empty, so a scenario's `/sync` never rests on a long poll and an
    /// absent section is absent from an answer that was given.
    func wake(_ account: RuleAccount, step: String) async throws {
        _ = try await call(
            .put, "user/\(RulePath.segment(account.userId))/account_data/org.fabric.wake", body: ["step": .string(step)],
            as: account)
    }

    /// A room `account` creates with `body`; its ID.
    func createRoom(_ account: RuleAccount, _ body: JSONValue = [:]) async throws -> String {
        try await call(.post, "createRoom", body: body, as: account).json.field("room_id")?.textValue ?? ""
    }
}

/// An account of a rule server.
struct RuleAccount: Sendable, Equatable {
    /// The user ID.
    let userId: String
    /// The device ID.
    let deviceId: String
    /// The access token.
    let token: String
    /// The password; empty for a guest.
    let password: String
}

/// An answer: its status and its body as JSON (`null` when it has none).
struct RuleAnswer: Sendable, Equatable {
    /// The status.
    let status: Int
    /// The body.
    let json: JSONValue

    /// The `errcode` of an error answer.
    var errcode: String? {
        json.field("errcode")?.textValue
    }

    /// The status and the `errcode`, `200` or `403 M_FORBIDDEN`.
    var outcome: String {
        errcode.map { "\(status) \($0)" } ?? "\(status)"
    }
}

/// The in-process server model behind a rule server: requests go through `MemoryHomeserver.exchange` with the
/// account's bearer token, as FabricNet's requests over `MemoryTransport` do.
final class ModelRuleServer: RuleServer {
    /// The server.
    let server: MemoryHomeserver
    /// Its model.
    let model: ServerModel
    /// The model's accounts by token.
    private let accounts = AccountBook()

    /// A model with guests allowed when `guests`.
    init(guests: GuestRegistration = .allowed) {
        server = MemoryHomeserver(time: ManualTimeSource())
        model = ServerModel(server: server, serverName: "fabric.test", guests: guests)
    }

    /// Converts and records a model account.
    private func record(_ account: ModelAccount) -> RuleAccount {
        let rule = RuleAccount(
            userId: account.userId.rawValue, deviceId: account.deviceId.rawValue,
            token: account.accessToken.revealForAuthorizationHeader(), password: "pw")
        accounts.insert(account, for: rule.token)
        return rule
    }

    func user(_ prefix: String) async throws -> RuleAccount {
        record(try model.registerUser("\(prefix)\(accounts.next())"))
    }

    func guest() async throws -> RuleAccount {
        record(try model.registerGuest())
    }

    func login(_ account: RuleAccount) async throws -> RuleAccount {
        record(try model.addDevice(for: try accounts.account(for: account.token)))
    }

    func makeFull(_ guest: RuleAccount) async throws {
        model.setGuestUpgrade(.inPlace(.kept))
        let request: JSONValue = ["password": "pw-full", "guest_access_token": .string(guest.token)]
        let challenge = try await call(.post, "register", body: request, as: nil)
        let session = challenge.json.field("session") ?? ""
        _ = try await call(
            .post, "register",
            body: request.setting(
                "auth", to: ["type": "m.login.registration_token", "token": "model-registration-token", "session": session]),
            as: nil)
        model.setGuestUpgrade(.asTuwunel)
    }

    func call(_ method: FabricAPI.HTTPMethod, _ path: String, query: [String: String], body: JSONValue?, as account: RuleAccount?)
        async throws -> RuleAnswer
    {
        let request = ServerRequest(
            method, "/_matrix/client/v3/" + path, query: query.keys.sorted().map { QueryItem(name: $0, value: query[$0] ?? "") },
            body: body.map { .bytes($0.encoded()) } ?? .empty,
            caller: account.map { .bearer(AccessToken($0.token)) } ?? .anonymous)
        guard case .answered(let answer) = await server.exchange(request) else {
            throw RuleServerFailure.noAnswer(path)
        }
        return RuleAnswer(status: answer.status, json: (try? JSONDocument.parse(answer.body).root.value()) ?? .null)
    }

    func connection(for account: RuleAccount) -> any PeerConnection {
        server
    }

    func unique(_ base: String) -> String {
        base
    }

    func syncsReceived() -> Int {
        server.count(matching: .sync)
    }

    func awaitSync(count: Int) async {
        _ = await server.awaitRequest(.sync, count: count)
    }

    func endHeldRequests() {
        server.shutDown()
    }

    /// The model account behind `account`.
    func modelAccount(_ account: RuleAccount) throws -> ModelAccount {
        try accounts.account(for: account.token)
    }
}

/// The model accounts of a `ModelRuleServer` by token, and a counter for localparts.
private final class AccountBook: Sendable {
    /// The accounts and the counter.
    private let state = Mutex(AccountBookState())

    /// Records `account` under `token`.
    func insert(_ account: ModelAccount, for token: String) {
        state.withLock { $0.accounts[token] = account }
    }

    /// The account recorded under `token`.
    func account(for token: String) throws -> ModelAccount {
        guard let account = state.withLock({ $0.accounts[token] }) else {
            throw RuleServerFailure.unknownAccount
        }
        return account
    }

    /// The next localpart number.
    func next() -> Int {
        state.withLock { state in
            state.counter += 1
            return state.counter
        }
    }
}

/// What an `AccountBook` holds.
private struct AccountBookState {
    /// Accounts by token.
    var accounts: [String: ModelAccount] = [:]
    /// The last localpart number.
    var counter = 0
}

/// A tuwunel tenant behind a rule server: raw HTTP requests to the shared server of the configuration.
struct TuwunelRuleServer: RuleServer {
    /// The tenant.
    let tenant: TestTenant

    /// A tenant on the shared server with guests allowed (and its operator) when `guests`, else the standard one.
    static func make(guests: Bool = true, test: String = #function) async throws -> TuwunelRuleServer {
        let configuration = guests ? ServerConfiguration(guests: .allowedWithOperator) : ServerConfiguration.standard
        return TuwunelRuleServer(tenant: try await ServerFarm.shared.tenant(configuration, test: test))
    }

    func user(_ prefix: String) async throws -> RuleAccount {
        let account = try await tenant.registerUser(prefix: prefix)
        return RuleAccount(
            userId: account.userID.rawValue, deviceId: account.deviceID.rawValue, token: account.accessToken,
            password: account.password)
    }

    func guest() async throws -> RuleAccount {
        let answer = try await tenant.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/register", query: ["kind": "guest"], body: [:]), as: nil)
        let json = try JSONDocument.parse(answer.body).root.value()
        guard let user = json.field("user_id")?.textValue, let device = json.field("device_id")?.textValue,
            let token = json.field("access_token")?.textValue
        else {
            throw RuleServerFailure.noAnswer("register?kind=guest: \(answer.text)")
        }
        await tenant.claim(try UserId(user))
        return RuleAccount(userId: user, deviceId: device, token: token, password: "")
    }

    func login(_ account: RuleAccount) async throws -> RuleAccount {
        let body: JSONValue = [
            "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(account.userId)],
            "password": .string(account.password),
        ]
        let json = try await call(.post, "login", body: body, as: nil).json
        guard let device = json.field("device_id")?.textValue, let token = json.field("access_token")?.textValue else {
            throw RuleServerFailure.noAnswer("login")
        }
        return RuleAccount(userId: account.userId, deviceId: device, token: token, password: account.password)
    }

    func makeFull(_ guest: RuleAccount) async throws {
        let operatorAccount = try tenant.operatorAccount()
        let path = "/_synapse/admin/v1/reset_password/\(RulePath.segment(guest.userId))"
        let answer = try await tenant.request(
            RawAdminRequest(method: .post, path: path, body: ["new_password": "pw-full", "logout_devices": false]),
            as: operatorAccount)
        guard answer.status == 200 else {
            throw RuleServerFailure.noAnswer("reset_password: \(answer.text)")
        }
    }

    func call(_ method: FabricAPI.HTTPMethod, _ path: String, query: [String: String], body: JSONValue?, as account: RuleAccount?)
        async throws -> RuleAnswer
    {
        let answer = try await tenant.request(
            RawAdminRequest(method: Self.harnessMethod(method), path: "/_matrix/client/v3/" + path, query: query, body: body),
            as: try account.map(Self.testAccount))
        return RuleAnswer(status: answer.status, json: (try? JSONDocument.parse(answer.body).root.value()) ?? .null)
    }

    func connection(for account: RuleAccount) -> any PeerConnection {
        TenantConnection(tenant: tenant, account: account)
    }

    func unique(_ base: String) -> String {
        tenant.name(base)
    }

    func syncsReceived() -> Int {
        0
    }

    func awaitSync(count: Int) async {}

    func endHeldRequests() {}

    /// The harness's method for a client-API method.
    static func harnessMethod(_ method: FabricAPI.HTTPMethod) -> FabricTestHarness.HTTPMethod {
        switch method {
        case .get: .get
        case .put: .put
        case .post: .post
        case .delete: .delete
        }
    }

    /// The harness account of `account`.
    static func testAccount(_ account: RuleAccount) throws -> TestAccount {
        TestAccount(
            userID: try UserId(account.userId), deviceID: try DeviceId(account.deviceId), accessToken: account.token,
            password: account.password)
    }
}

/// An `InProcessPeer`'s requests carried to a tuwunel tenant in plain HTTP, as `account`.
struct TenantConnection: PeerConnection {
    /// The tenant.
    let tenant: TestTenant
    /// The peer's account.
    let account: RuleAccount

    func exchange(_ request: ServerRequest) async -> ServerReply {
        var body: JSONValue?
        if case .parsed(let document) = request.body.json {
            body = try? document.root.value()
        }
        let query = Dictionary(request.query.map { ($0.name, $0.value) }, uniquingKeysWith: { $1 })
        do {
            let testAccount = try TuwunelRuleServer.testAccount(account)
            let answer = try await tenant.request(
                RawAdminRequest(method: TuwunelRuleServer.harnessMethod(request.method), path: request.path, query: query, body: body), as: testAccount)
            return .answered(
                DeliveredAnswer(
                    status: answer.status, headers: ResponseHeaders(fields: []), body: Array(answer.body),
                    serverDate: .unknown(.notReportedByServer)))
        } catch {
            return .failed(.connectionLost)
        }
    }
}

/// Path segments of rule requests.
enum RulePath {
    /// `text` percent-encoded as one path segment.
    static func segment(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? text
    }
}

/// Why a rule server could not do what a scenario asked.
enum RuleServerFailure: Error {
    /// A request got no usable answer.
    case noAnswer(String)
    /// The account is not one this server made.
    case unknownAccount
}
