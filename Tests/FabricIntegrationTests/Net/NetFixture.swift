import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricTestDoubles
import FabricTestHarness
import FabricTestTime
import Foundation
import Synchronization

/// The real coordinator (URLSession transport) talking to tuwunel through the fault proxy, on a test clock.
///
/// The server is a tenant of the test process's shared server of the configuration (`ScenarioServer`), so a scenario
/// pays for its registrations and never for a server start; its proxy listener is the scenario's own. The
/// coordinator's deadlines, pauses, breakers and debounces run on `clocks`, which only the test moves; the proxy runs
/// on its own clock (real, or virtual when a test must withhold an answer for 90 s). Network observations reach the
/// coordinator through a `NetworkFeed`, as PN's system events will in the runtime.
struct NetFixture: Sendable {
    /// The server.
    let server: ScenarioServer
    /// The proxy in front of it.
    let proxy: FaultProxy
    /// How the proxy shows the server to Fabric's requests (`asIs` outside server-quirk cases).
    let face: ServerFace
    /// The signed-in user.
    let alice: TestAccount
    /// The coordinator's clocks.
    let clocks: TestTimeSource
    /// The coordinator under test.
    let coordinator: RequestCoordinator
    /// Alice's account key.
    let account: AccountKey
    /// Network observations for the coordinator; tests send them through `observe(_:)`, which returns once the
    /// coordinator applied each.
    private let network: NetworkFeed

    /// Runs `body` against a server of `configuration` (tuwunel unless `homeserver` says otherwise), a proxy listener showing the server to Fabric as `face` and a
    /// fresh coordinator, and tears everything down afterwards; the body is one scenario, so every account store opened inside it is audited when it ends
    /// (BB-A9, `ScenarioAudit`).
    static func with<Result: Sendable>(
        configuration: ServerConfiguration = .standard, proxyClock: ProxyClock = .real, face: ServerFace = .asIs,
        spill: SpillLocation = .memoryOnly, homeserver: HomeserverKind = .tuwunel, body: @Sendable (NetFixture) async throws -> Result
    ) async throws -> Result {
        try await ScenarioAudit.scope {
            try await ScenarioServer.with(configuration, proxyClock: proxyClock, face: face, homeserver: homeserver) { server, proxy in
                try await run(
                    server: server, proxy: proxy, face: face, alice: try await server.registerUser(prefix: "alice"), spill: spill, body: body)
            }
        }
    }

    /// Runs `body` as `alice`, a seeded account of the process's pagination-history server (`PaginationHistory`), behind
    /// a proxy listener of the scenario's own, with a fresh coordinator; nothing is registered, and the server keeps
    /// running for the other contract tests. The listener shows the server to Fabric's requests as `face` makes it: as it
    /// is (`asIs`) for the contract tests, which read tuwunel's own answers, or as a server-quirk case's face; the face
    /// is the listener's alone, so it never reaches another test of the shared server. Audited as one scenario, as
    /// `with(configuration:proxyClock:face:spill:body:)`.
    static func with<Result: Sendable>(
        seeded history: PaginationHistory, as alice: TestAccount, proxyClock: ProxyClock = .real, face: ServerFace = .asIs,
        body: @Sendable (NetFixture) async throws -> Result
    ) async throws -> Result {
        try await ScenarioAudit.scope {
            let server = ScenarioServer.seeded(history)
            let proxy = try await server.proxy(clock: proxyClock)
            let outcome: Swift.Result<Result, any Error>
            do {
                try await face.apply(to: proxy)
                outcome = .success(try await run(server: server, proxy: proxy, face: face, alice: alice, spill: .memoryOnly, body: body))
            } catch {
                outcome = .failure(error)
            }
            return try await server.close(proxy, after: outcome)
        }
    }

    /// Runs `body` as `alice`, a seeded account of `instance` (a server of a prebuilt database the test started for itself,
    /// such as `SearchCoverageAccount`'s), behind a proxy listener of its own, with a fresh coordinator; nothing is
    /// registered. The server is stopped with the scenario. Audited as one scenario.
    static func with<Result: Sendable>(
        owned instance: TuwunelInstance, as alice: TestAccount, proxyClock: ProxyClock = .real,
        body: @Sendable (NetFixture) async throws -> Result
    ) async throws -> Result {
        try await ScenarioAudit.scope {
            let server = ScenarioServer.exclusive(instance)
            let proxy = try await server.proxy(clock: proxyClock)
            let outcome: Swift.Result<Result, any Error>
            do {
                outcome = .success(try await run(server: server, proxy: proxy, face: .asIs, alice: alice, spill: .memoryOnly, body: body))
            } catch {
                outcome = .failure(error)
            }
            return try await server.close(proxy, after: outcome)
        }
    }

    /// Builds the coordinator for `alice` and runs `body` while the coordinator follows the network feed.
    private static func run<Result: Sendable>(
        server: ScenarioServer, proxy: FaultProxy, face: ServerFace, alice: TestAccount, spill: SpillLocation,
        body: @Sendable (NetFixture) async throws -> Result
    ) async throws -> Result {
        let account = try AccountKey("00112233445566778899aabbccddeeff")
        if case .accounts(let paths, _) = spill {
            // The account directory with its `staging/spill/`, as the store's creation makes them (backbone 3.1): a
            // spill never creates the account directory.
            try FileManager.default.createDirectory(at: paths.account(account).spill, withIntermediateDirectories: true)
        }
        let clocks = TestTimeSource()
        let homeserver = try HomeserverURL(validating: proxy.url.absoluteString)
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: SingleAccount(account: account, homeserver: homeserver),
                credentials: StaticToken(token: AccessToken(alice.accessToken)),
                transport: URLSessionTransport(appVersion: "test"), time: clocks.timeSource, spill: spill))
        let network = NetworkFeed()
        let fixture = NetFixture(
            server: server, proxy: proxy, face: face, alice: alice, clocks: clocks, coordinator: coordinator, account: account,
            network: network)
        let follow = clocks.activity.root("net.follow") { await coordinator.follow(network.observations) }
        let result: Swift.Result<Result, any Error>
        do {
            result = .success(try await body(fixture))
        } catch {
            result = .failure(error)
        }
        network.finish()
        await follow.value
        return try result.get()
    }

    /// Alice's scope.
    var scope: RequestScope { .account(account) }

    /// Options with a fresh trace.
    func options(_ priority: RequestPriority = .userInitiated, dependency: RemoteDependency = .homeserverOnly) -> SendOptions {
        SendOptions(priority: priority, dependency: dependency, trace: .random())
    }

    /// Creates a room as alice directly on the server and returns its ID.
    func createRoom(name: String) async throws -> RoomId {
        let response = try await server.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: ["name": .string(name)]), as: alice
        ).requiring(status: 200..<300, path: "createRoom")
        return try RoomId(try response.document().root.decode(String.self, at: "room_id"))
    }

    /// Sends a text as alice directly on the server and returns the event ID.
    func sendText(_ text: String, to room: RoomId) async throws -> String {
        let response = try await server.request(
            RawAdminRequest(
                method: .put, path: "/_matrix/client/v3/rooms/\(room.rawValue)/send/m.room.message/\(UUID().uuidString)",
                body: ["msgtype": "m.text", "body": .string(text)]),
            as: alice
        ).requiring(status: 200..<300, path: "send")
        return try response.document().root.decode(String.self, at: "event_id")
    }

    /// Uploads `data` directly to the server and returns its content URI.
    func upload(_ data: Data) async throws -> MxcUri {
        let response = try await server.request(
            RawAdminRequest(method: .post, path: "/_matrix/media/v3/upload", upload: RawAdminRequest.Upload(data: data, contentType: "application/octet-stream")),
            as: alice
        ).requiring(status: 200..<300, path: "upload")
        return try MxcUri(try response.document().root.decode(String.self, at: "content_uri"))
    }

    /// The `/sync` continuations the proxy has seen for alice.
    func syncContinuations() async throws -> Int {
        try await proxy.counters().sync(token: alice.accessToken, since: .present)?.total ?? 0
    }

    /// Sends `observation` to the coordinator and returns once the coordinator has applied it: a wake once its
    /// epoch advanced, a path change once its debounce timer started at the clock's current instant. Moving the clock
    /// before that would start the timer late, and the next change could then cancel it.
    func observe(_ observation: NetworkObservation) async {
        await network.apply(observation)
    }

    /// Moves the coordinator's clocks forward by `duration` in steps of `step`: each step wakes the timers whose
    /// deadlines it passes in deadline order and returns once what they woke has settled (`ManualTimeSource.advance`),
    /// so a debounce that comes due advances the epoch before the next step, and a request a woken timer sends is
    /// issued before the clock moves on.
    func advance(by duration: Duration, step: Duration) async {
        await clocks.settle()
        var moved = Duration.zero
        while moved < duration {
            let next = min(step, duration - moved)
            await clocks.advance(by: next)
            moved += next
        }
    }
}

/// One account at one homeserver.
struct SingleAccount: AccountEndpoints {
    /// The account.
    let account: AccountKey
    /// Its homeserver (the proxy).
    let homeserver: HomeserverURL

    /// The homeserver of the account.
    func homeserver(of account: AccountKey) async -> HomeserverLookup {
        account == self.account ? .found(homeserver) : .notRegistered
    }
}

/// A token that never changes.
struct StaticToken: CredentialSource {
    /// The token.
    let token: AccessToken

    /// The token at the initial generation.
    func current(for account: AccountKey) async -> CredentialRead {
        .token(token, .initial, .member)
    }

    /// No refresh exists here; the request fails as the credential layer of a reader would make it wait.
    func tokenRejected(_ rejection: TokenRejection) async -> CredentialRecovery {
        .softLoggedOut
    }

    /// Never changes.
    func generationChanges(_ account: AccountKey) -> TrackedStream<CredentialGeneration> {
        let changes = TrackedStream<CredentialGeneration>.makeStream()
        changes.continuation.finish()
        return changes.stream
    }
}

/// The result of a call that throws `NetworkFailure`, as a value.
func netOutcome<Value: Sendable>(_ body: () async throws(NetworkFailure) -> Value) async -> Result<Value, NetworkFailure> {
    do {
        return .success(try await body())
    } catch {
        return .failure(error)
    }
}

/// The failure of a result.
extension Result where Failure == NetworkFailure {
    /// The failure, `nil` for a success.
    var networkFailure: NetworkFailure? {
        switch self {
        case .success: nil
        case .failure(let failure): failure
        }
    }
}

/// Reads `next_batch` from a raw `/sync` body.
func nextBatch(of body: RawResponseBody) throws -> SyncToken {
    guard case .memory(let bytes) = body.body else {
        throw NetTestFailure.spilledBody
    }
    return try SyncToken(try JSONDocument.parse(bytes).root.decode(String.self, at: "next_batch"))
}

/// Why a net integration test could not proceed.
enum NetTestFailure: Error {
    /// A body that was expected in memory spilled.
    case spilledBody
    /// The coordinator answered a request with an unexpected failure.
    case unexpected(NetworkFailure)
    /// A progress stream ended before the bytes a test awaited on it.
    case progressEnded
}
