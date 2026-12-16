import FabricCore
import FabricJSON
import FabricNet
import FabricTestHarness
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// The server side of an integration scenario (ES 1.13.1, docs/TESTING.md 3): a tenant of the test process's shared
/// server of a configuration (`ServerFarm`), or, for the one configuration no tenant may share, a server of the
/// scenario's own.
///
/// A scenario fixture asks for its server here instead of starting one, so what it pays is its registrations: the
/// farm's server of the configuration runs already, and no test waits for another test's server to stop. Its users
/// and the names it shows on global surfaces (`name(_:)`) are the tenant's own, and its proxy listener refuses every
/// other tenant's token (`with(_:proxyClock:_:)` checks that none arrived).
///
/// ```swift
/// try await ScenarioServer.with(.standard, proxyClock: .virtual) { server, proxy in
///     let alice = try await server.registerUser(prefix: "alice")
/// }
/// ```
enum ScenarioServer: Sendable {
    /// A tenant of the farm's shared server.
    case tenant(TestTenant)
    /// A server of the scenario's own, for a configuration whose state another test would change
    /// (`ServerConfiguration.sharing`); it stops when the scenario ends.
    case exclusive(TuwunelInstance)
    /// The process's server of the seeded pagination history (`PaginationHistory`), which every contract test reads as
    /// the same seeded Alice: nobody registers or writes there, and it keeps running when the scenario ends.
    case seeded(PaginationHistory)

    /// Runs `body` with a server of `configuration` and the scenario's proxy listener in front of it, whose delays
    /// and `/sync` long polls wait on `proxyClock` and which shows Fabric's requests the server as `face` makes it
    /// (`ServerFace.apply(to:)`), and closes both afterwards; `use` says whether the server may be a shared one.
    ///
    /// When `body` returned, the scenario also fails with `ScenarioServerFailure.foreignTokens` if its listener
    /// refused another tenant's token: a request of this test carried a credential of a test it shares the server
    /// with, which only a leak between tests makes happen. An exclusive server's listener belongs to no tenant and
    /// counts none.
    static func with<Result: Sendable>(
        _ configuration: ServerConfiguration, proxyClock: ProxyClock = .real, face: ServerFace = .asIs, use: ServerUse = .tenant,
        homeserver: HomeserverKind = .tuwunel, _ body: @Sendable (ScenarioServer, FaultProxy) async throws -> Result
    ) async throws -> Result {
        let server = try await open(configuration, use: use, homeserver: homeserver)
        let proxy: FaultProxy
        do {
            proxy = try await server.proxy(clock: proxyClock)
        } catch {
            await server.close(retaining: .keep)
            throw error
        }
        do {
            try await face.apply(to: proxy)
        } catch {
            return try await server.close(proxy, after: Swift.Result<Result, any Error>.failure(error))
        }
        let outcome: Swift.Result<Result, any Error>
        do {
            outcome = .success(try await body(server, proxy))
        } catch {
            outcome = .failure(error)
        }
        return try await server.close(proxy, after: outcome)
    }

    /// Ends a scenario that ran on this server behind `proxy` and ended with `outcome`: closes the listener, then the
    /// server (a shared one keeps running), keeping an exclusive server's folder when the scenario failed, and returns
    /// the scenario's value or rethrows its error. A scenario that passed fails with
    /// `ScenarioServerFailure.foreignTokens` when its listener refused another tenant's token. A fixture that cannot
    /// run its body inside `with(_:proxyClock:_:)` (a main-actor body) opens the server and its listener itself and
    /// ends with this.
    func close<Result>(_ proxy: FaultProxy, after outcome: Swift.Result<Result, any Error>) async throws -> Result {
        let foreign: Swift.Result<Int, HarnessFailure>
        do throws(HarnessFailure) {
            foreign = .success(try await proxy.counters().foreignToken)
        } catch {
            foreign = .failure(error)
        }
        await proxy.stop()
        switch outcome {
        case .success: await close(retaining: .discard)
        case .failure: await close(retaining: .keep)
        }
        let result = try outcome.get()
        let refused = try foreign.get()
        guard refused == 0 else {
            throw ScenarioServerFailure.foreignTokens(refused)
        }
        return result
    }

    /// A server of `configuration`: a new tenant of the farm's server when the configuration may be shared and `use`
    /// allows it, else a server started for the caller, which `close(retaining:)` stops. The tenant's tag is made from
    /// the running test's name and file, so a user or room in the shared server's log leads back to the test.
    static func open(_ configuration: ServerConfiguration, use: ServerUse = .tenant, homeserver: HomeserverKind = .tuwunel)
        async throws(HarnessFailure) -> ScenarioServer
    {
        switch (configuration.sharing, use) {
        case (.shared, .tenant):
            let test = Test.current
            return .tenant(
                try await ServerFarm.shared.tenant(
                    configuration, on: homeserver, test: test?.name ?? "unnamed", file: test?.sourceLocation.fileID ?? "unknown"))
        case (.exclusive, _), (_, .own):
            return .exclusive(try await TuwunelInstance.start(InstanceVariant(suite: "scenario", configuration: configuration)))
        }
    }

    /// The server's own address; a proxy listener of the scenario forwards to it, and peers (nio, raw requests) talk
    /// to it directly.
    var serverURL: URL {
        switch self {
        case .tenant(let tenant): tenant.serverURL
        case .exclusive(let instance): instance.serverURL
        case .seeded(let history): history.serverURL
        }
    }

    /// The server name of the configuration.
    var serverName: String {
        switch self {
        case .tenant(let tenant): tenant.serverName
        case .exclusive(let instance): instance.serverName
        case .seeded(let history): history.serverName
        }
    }

    /// The token users register with.
    var registrationToken: String {
        switch self {
        case .tenant(let tenant): tenant.registrationToken
        case .exclusive(let instance): instance.registrationToken
        case .seeded(let history): history.registrationToken
        }
    }

    /// `base` made unique to this scenario on its server, for everything other tests on the server can see (aliases,
    /// public room names, display names searched in the user directory); a server of the scenario's own shows nobody
    /// else's names, so `base` stays as it is there.
    func name(_ base: String) -> String {
        switch self {
        case .tenant(let tenant): tenant.name(base)
        case .exclusive, .seeded: base
        }
    }

    /// Registers a user by raw two-step UIA with the server's registration token; on a shared server its localpart
    /// carries the tenant's tag.
    func registerUser(prefix: String) async throws(HarnessFailure) -> TestAccount {
        switch self {
        case .tenant(let tenant): try await tenant.registerUser(prefix: prefix)
        case .exclusive(let instance): try await instance.registerUser(prefix: prefix)
        case .seeded: throw .invalidVariant(reason: "the seeded pagination history's accounts are fixed; its scenarios only read")
        }
    }

    /// A raw request to the server as `account`, or unauthenticated when `account` is `nil`.
    func request(_ request: RawAdminRequest, as account: TestAccount?) async throws(HarnessFailure) -> RawJSONResponse {
        switch self {
        case .tenant(let tenant): try await tenant.request(request, as: account)
        case .exclusive(let instance): try await instance.request(request, as: account)
        case .seeded(let history): try await history.request(request, as: account)
        }
    }

    /// A new device for this tenant's test account, signed in directly on the scenario server.
    func anotherDevice(of account: TestAccount, named name: String? = nil) async throws -> TestAccount {
        var body: JSONObject = [
            "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(account.userID.rawValue)],
            "password": .string(account.password),
        ]
        if let name { body["initial_device_display_name"] = .string(name) }
        let login = try await request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/login", body: .object(body)), as: nil)
            .requiring(status: 200..<300, path: "login").document().root
        return TestAccount(
            userID: account.userID, deviceID: try login.decode(DeviceId.self, at: "device_id"),
            accessToken: try login.decode(String.self, at: "access_token"), password: account.password)
    }

    /// The server's operator, the one account that is an administrator; a configuration without the admin room has
    /// none.
    func operatorAccount() async throws(HarnessFailure) -> TestAccount {
        switch self {
        case .tenant(let tenant): try tenant.operatorAccount()
        case .exclusive(let instance): try await instance.admin()
        case .seeded: throw .invalidVariant(reason: "a prebuilt database names no operator account")
        }
    }

    /// The admin room's ID, resolved from its `#admins` alias as the operator, its only member: a test reads what
    /// tuwunel posts there (reports) as `operatorAccount()`. On a shared server the room holds every tenant's posts,
    /// so a test looks for its own.
    func adminRoomID() async throws(HarnessFailure) -> String {
        let admin = try await operatorAccount()
        let alias = "#admins:\(serverName)".addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        let path = "/_matrix/client/v3/directory/room/\(alias)"
        let resolved = try await request(RawAdminRequest(method: .get, path: path), as: admin).requiring(status: 200..<300, path: path)
        do {
            return try resolved.document().root.decode(String.self, at: "room_id")
        } catch {
            throw .malformed(what: "the admin room's alias", reason: String(describing: error))
        }
    }

    /// A proxy listener of the scenario in front of the server: on a shared server the tenant's own (virtual long
    /// polls, other tenants' tokens refused), on an exclusive one a listener that belongs to no tenant.
    func proxy(clock: ProxyClock) async throws(HarnessFailure) -> FaultProxy {
        switch self {
        case .tenant(let tenant): try await tenant.proxy(clock: clock)
        case .exclusive(let instance): try await FaultProxy.start(upstream: instance.serverURL, clock: clock)
        case .seeded(let history): try await history.proxy(clock: clock)
        }
    }

    /// The last lines of the server's log, attached to failing tests.
    func logTail(lines: Int) -> String {
        switch self {
        case .tenant(let tenant): tenant.logTail(lines: lines)
        case .exclusive(let instance): instance.logTail(lines: lines)
        case .seeded(let history): history.logTail(lines: lines)
        }
    }

    /// Ends the scenario's use of the server: a shared server keeps running for the other tenants, a server of the
    /// scenario's own stops and keeps its folder when `retaining` says so.
    func close(retaining: DirectoryRetention) async {
        switch self {
        case .tenant, .seeded: break
        case .exclusive(let instance): await instance.stop(retaining: retaining)
        }
    }
}

/// Whether a scenario may share its server with other tests.
enum ServerUse: Sendable, Equatable {
    /// As a tenant of the farm's server, when the configuration may be shared: the default.
    case tenant
    /// On a server of its own, because the scenario acts with an account every tenant of a shared server would share
    /// or reads what tuwunel answers wrongly while other tests write to it (`reason` says which); a configuration no
    /// tenant may share gets one whatever the use.
    case own(reason: String)

    /// The use of a scenario that reads a world-readable room as a user outside it (room `initialSync`, `/events`
    /// peeking): tuwunel 1.9.3 leaves the room's newest events out of those answers while other tenants write to the
    /// same server at the same moment (seen 2026-11-03 in repeated runs, never on a server of the test's own), so such
    /// a test reads on a server no other test writes to.
    static let outsiderReadsWorldReadableRoom = ServerUse.own(
        reason: "tuwunel leaves a world-readable room's newest events out of an outsider's reads while other tenants write")

    /// The use of a scenario whose browser signs in on tuwunel's native OAuth pages: tuwunel 1.9.3 answers the sign-in
    /// form's `POST /_tuwunel/oidc/native` 429 once a few sign-ins from one client address come together, whatever
    /// `oidc_rc_*` says (seen 2026-11-03), and every tenant signs in from 127.0.0.1, so such a scenario signs in on a
    /// server no other test signs in on.
    static let nativeOAuthSignIn = ServerUse.own(
        reason: "tuwunel throttles its native OAuth sign-in form per client address, and every tenant signs in from 127.0.0.1")
}

/// Why a scenario failed after its body passed.
enum ScenarioServerFailure: Error, Equatable {
    /// The scenario's proxy listener refused this many requests that carried another tenant's access token.
    case foreignTokens(Int)
}

/// Network observations for a coordinator's `follow` loop that tell the test when the loop applied each one.
///
/// `follow` asks for its next observation only after it applied the last one, so the n-th observation is applied once
/// the loop has asked n + 1 times; `apply(_:)` sends one and waits for that ask, an event, so nothing polls and nothing
/// waits for a deadline. The stream underneath is a `TrackedStream`, so the loop waiting for its next observation is
/// a tracked wait, and a manual clock's `settle()` and `advance(by:)` see it idle.
final class NetworkFeed: Sendable {
    /// What the coordinator's `follow` reads.
    let observations: FeedObservations
    /// Feeds `observations`.
    private let continuation: TrackedStream<NetworkObservation>.Continuation
    /// The observations sent so far.
    private let sent = Mutex(0)

    /// An empty feed.
    init() {
        let pair = TrackedStream<NetworkObservation>.makeStream()
        continuation = pair.continuation
        observations = FeedObservations(base: pair.stream, asks: CountWaiters())
    }

    /// Sends `observation` and returns once the loop applied it: its epoch advanced, or its debounce timer started at
    /// the clock's current instant. Moving the clock before that would start the timer late.
    func apply(_ observation: NetworkObservation) async {
        let number = sent.withLock { sent in
            sent += 1
            return sent
        }
        continuation.yield(observation)
        await observations.asks.wait(atLeast: number + 1)
    }

    /// Ends the feed, which ends the loop that follows it.
    func finish() {
        continuation.finish()
    }
}

/// The observations of a `NetworkFeed`, counting every time the reader asks for the next one.
struct FeedObservations: AsyncSequence, Sendable {
    /// One observation.
    typealias Element = NetworkObservation
    /// Reading never fails.
    typealias Failure = Never

    /// The stream of observations.
    let base: TrackedStream<NetworkObservation>
    /// How many times the reader asked.
    let asks: CountWaiters

    /// An iterator that counts each ask before it waits.
    func makeAsyncIterator() -> Iterator {
        Iterator(base: base.makeAsyncIterator(), asks: asks)
    }

    /// Reads `base`, counting each ask.
    struct Iterator: AsyncIteratorProtocol {
        /// The stream's iterator.
        var base: TrackedStream<NetworkObservation>.Iterator
        /// Where asks are counted.
        let asks: CountWaiters

        /// Counts the ask, then waits for the next observation.
        mutating func next() async -> NetworkObservation? {
            asks.increment()
            return await base.next()
        }
    }
}
