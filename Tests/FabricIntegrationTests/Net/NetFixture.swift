import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricTestDoubles
import FabricTestHarness
import Foundation
import Synchronization

/// The real coordinator (URLSession transport) talking to tuwunel through the fault proxy, on a test clock.
///
/// The coordinator's deadlines, pauses, breakers and debounces run on `clocks`, which only the test moves;
/// the proxy runs on its own clock (real, or virtual when a test must withhold an answer for 90 s). Network
/// observations reach the coordinator through `network`, as PN's system events will in the runtime.
struct NetFixture: Sendable {
    /// The server.
    let instance: TuwunelInstance
    /// The proxy in front of it.
    let proxy: FaultProxy
    /// The signed-in user.
    let alice: TestAccount
    /// The coordinator's clocks.
    let clocks: TestTimeSource
    /// The coordinator under test.
    let coordinator: RequestCoordinator
    /// Alice's account key.
    let account: AccountKey
    /// Alice's token as the coordinator reads it, with every rejection the coordinator reported.
    let credentials: RecordingToken
    /// Network observations for the coordinator; tests send them through `observe(_:)`, which waits for the
    /// coordinator to apply each.
    private let network: AsyncStream<NetworkObservation>.Continuation

    /// Runs `body` against a fresh server, proxy and coordinator, and tears everything down afterwards; the body is
    /// one scenario, so every account store opened inside it is audited when it ends (BB-A9, `ScenarioAudit`). A
    /// timed test without `reservedServerSlots` fails at once (`ServerSlotFailure`) instead of waiting for a server
    /// slot inside its limit.
    static func with<Result: Sendable>(
        variant: InstanceVariant = InstanceVariant(suite: "net"), proxyClock: ProxyClock = .real,
        spill: SpillLocation = .memoryOnly, body: @Sendable (NetFixture) async throws -> Result
    ) async throws -> Result {
        try ReservedServerSlots.requireReservationWhenTimed()
        return try await ScenarioAudit.scope {
            try await run(variant: variant, proxyClock: proxyClock, spill: spill, body: body)
        }
    }

    /// Starts the server, proxy and coordinator, runs `body` and tears everything down.
    private static func run<Result: Sendable>(
        variant: InstanceVariant, proxyClock: ProxyClock, spill: SpillLocation, body: @Sendable (NetFixture) async throws -> Result
    ) async throws -> Result {
        let instance = try await TuwunelInstance.start(variant)
        let proxy: FaultProxy
        let alice: TestAccount
        do {
            proxy = try await FaultProxy.start(upstream: instance.baseURL, clock: proxyClock)
            alice = try await instance.registerUser(prefix: "alice")
        } catch {
            await instance.stop(retaining: .keep)
            throw error
        }
        let clocks = TestTimeSource()
        let account = try AccountKey("00112233445566778899aabbccddeeff")
        let homeserver = try HomeserverURL(validating: proxy.url.absoluteString)
        let credentials = RecordingToken(token: AccessToken(alice.accessToken))
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: SingleAccount(account: account, homeserver: homeserver),
                credentials: credentials,
                transport: URLSessionTransport(appVersion: "test"), time: clocks.timeSource, spill: spill))
        let (observations, network) = AsyncStream.makeStream(of: NetworkObservation.self)
        let fixture = NetFixture(
            instance: instance, proxy: proxy, alice: alice, clocks: clocks, coordinator: coordinator, account: account,
            credentials: credentials, network: network)
        let result: Swift.Result<Result, any Error> = await withTaskGroup(of: Void.self) { group in
            group.addTask { await coordinator.follow(observations) }
            let result: Swift.Result<Result, any Error>
            do {
                result = .success(try await body(fixture))
            } catch {
                result = .failure(error)
            }
            network.finish()
            await group.waitForAll()
            return result
        }
        await proxy.stop()
        switch result {
        case .success:
            await instance.stop()
        case .failure:
            await instance.stop(retaining: .keep)
        }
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
        let response = try await instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: ["name": .string(name)]), as: alice
        ).requiring(status: 200..<300, path: "createRoom")
        return try RoomId(try response.document().root.decode(String.self, at: "room_id"))
    }

    /// Sends a text as alice directly on the server and returns the event ID.
    func sendText(_ text: String, to room: RoomId) async throws -> String {
        let response = try await instance.request(
            RawAdminRequest(
                method: .put, path: "/_matrix/client/v3/rooms/\(room.rawValue)/send/m.room.message/\(UUID().uuidString)",
                body: ["msgtype": "m.text", "body": .string(text)]),
            as: alice
        ).requiring(status: 200..<300, path: "send")
        return try response.document().root.decode(String.self, at: "event_id")
    }

    /// Uploads `data` directly to the server and returns its content URI.
    func upload(_ data: Data) async throws -> MxcUri {
        let response = try await instance.request(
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
    /// epoch advanced, a path change once its debounce timer started at the clock's current instant. Moving
    /// the clock before that would start the timer late, and the next change could then cancel it.
    func observe(_ observation: NetworkObservation) async throws {
        let before = await coordinator.networkFollowProgress.observationsApplied
        network.yield(observation)
        try await eventually("the coordinator applies \(observation)") {
            await coordinator.networkFollowProgress.observationsApplied > before
        }
    }

    /// Moves the coordinator's clocks forward in steps, letting woken work run between them; after each step
    /// it waits until a debounce whose settle time passed has advanced the epoch, so the next observation
    /// never reaches a timer that is due but has not fired.
    func advance(by duration: Duration, step: Duration) async throws {
        var moved = Duration.zero
        while moved < duration {
            let next = min(step, duration - moved)
            clocks.advanceAwake(by: next)
            moved += next
            for _ in 0..<50 {
                await Task.yield()
            }
            try await eventually("the due epoch debounce fires") {
                await coordinator.networkFollowProgress.debounce != .due
            }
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
        .token(token, .initial)
    }

    /// No refresh exists here; the request fails as the credential layer of a reader would make it wait.
    func tokenRejected(_ rejection: TokenRejection) async -> CredentialRecovery {
        .softLoggedOut
    }

    /// Never changes.
    func generationChanges(_ account: AccountKey) -> AsyncStream<CredentialGeneration> {
        AsyncStream { $0.finish() }
    }
}

/// A token that never changes and keeps every rejection the coordinator reports, so a test can show that an answer
/// did or did not end the session (backbone 5.1: a rejected token is the only path to a soft logout).
final class RecordingToken: CredentialSource {
    /// The token.
    private let token: AccessToken
    /// The rejections reported so far.
    private let reported = Mutex<[TokenRejection]>([])

    /// A source handing out `token`.
    init(token: AccessToken) {
        self.token = token
    }

    /// The rejections the coordinator reported, oldest first.
    var rejections: [TokenRejection] { reported.withLock { $0 } }

    /// The token at the initial generation.
    func current(for account: AccountKey) async -> CredentialRead {
        .token(token, .initial)
    }

    /// Keeps the rejection; no refresh exists here, so the session ends as a reader's would.
    func tokenRejected(_ rejection: TokenRejection) async -> CredentialRecovery {
        reported.withLock { $0.append(rejection) }
        return .softLoggedOut
    }

    /// Never changes.
    func generationChanges(_ account: AccountKey) -> AsyncStream<CredentialGeneration> {
        AsyncStream { $0.finish() }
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

/// Whether a raw `/sync` body contains `text`.
func syncBody(_ body: RawResponseBody, contains text: String) -> Bool {
    guard case .memory(let bytes) = body.body else {
        return false
    }
    return String(decoding: bytes, as: UTF8.self).contains(text)
}

/// Why a net integration test could not proceed.
enum NetTestFailure: Error {
    /// A body that was expected in memory spilled.
    case spilledBody
    /// The coordinator answered a request with an unexpected failure.
    case unexpected(NetworkFailure)
}
