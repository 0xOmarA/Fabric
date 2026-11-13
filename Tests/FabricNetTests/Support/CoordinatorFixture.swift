import FabricAPI
import FabricCore
import FabricNet
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// A coordinator over a scripted transport, a manual time source, one account and scripted credentials.
///
/// Every call a test makes runs as a tracked task of the time source's activity (`call`, `start`), so `settle()`
/// returns once the coordinator has done everything the last stimulus set off: each caller is parked on the wire (an
/// external wait), on a slot, a pause, a breaker, a credential change or the clock. `advance(by:)` settles first, so a
/// delay is always measured from the instant it was registered at, then moves the clock and wakes the due sleepers one
/// at a time.
struct CoordinatorFixture: Sendable {
    /// The coordinator under test.
    let coordinator: RequestCoordinator
    /// The fake wire.
    let transport: ScriptedTransport
    /// The clocks and the activity every call of the test is counted in.
    let time: ManualTimeSource
    /// The credentials.
    let credentials: ScriptedCredentials
    /// The account every account-scoped request uses.
    let account: AccountKey
    /// Its homeserver.
    let homeserver: HomeserverURL
    /// The census the coordinator counts in, over the time source's activity (backbone 6.4).
    let census: ResourceCensus
    /// The registry the coordinator reads the account's homeserver from: readable unless a test says otherwise.
    let registry: ScriptedRegistry

    /// A fixture reading tokens from `credentials` whose transport answers through `responder` and completes
    /// cancellations as `cancellation` says; coordinator retries wait their full backoff unless `jitter` says otherwise,
    /// and `/sync` bodies stay in memory unless `spill` names an account location.
    init(
        credentials: ScriptedCredentials = ScriptedCredentials(),
        cancellation: CancellationTiming = .atOnce,
        jitter: JitterSource = .none,
        spill: SpillLocation = .memoryOnly,
        responder: @escaping @Sendable (TransportRequest) -> ScriptedReply? = { _ in nil }
    ) throws {
        time = ManualTimeSource()
        census = ResourceCensus(activity: time.activity)
        transport = ScriptedTransport(cancellation: cancellation, responder: responder)
        self.credentials = credentials
        account = try AccountKey("0123456789abcdef0123456789abcdef")
        homeserver = try HomeserverURL(validating: "https://matrix.fabric.test")
        registry = ScriptedRegistry(homeservers: [account: homeserver])
        let source = time.timeSource
        coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: registry, credentials: credentials,
                transport: transport, time: source, receipts: source, jitter: jitter, backstops: .following(source),
                spill: spill, census: census))
    }

    /// The account scope.
    var scope: RequestScope { .account(account) }

    /// Starts `operation` as a tracked task, so `settle()` waits until it reaches its next wait.
    func start<Value: Sendable>(_ label: String, _ operation: @escaping @Sendable () async -> Value) -> Task<Value, Never> {
        time.activity.root(label) { await operation() }
    }

    /// Starts a coordinator call as a tracked task; its value is the call's result.
    func call<Value: Sendable>(
        _ label: String = "test.call", _ body: @escaping @Sendable () async throws(NetworkFailure) -> Value
    ) -> Task<Result<Value, NetworkFailure>, Never> {
        start(label) { await outcome(body) }
    }

    /// Returns once every tracked task has reached a wait or finished.
    func settle() async {
        await time.settle()
    }

    /// Settles, then moves both clocks by `duration`, waking the due sleepers one at a time in deadline order.
    func advance(by duration: Duration) async {
        await time.settle()
        await time.advance(by: duration)
    }

    /// Send options with a fresh trace.
    func options(_ priority: RequestPriority = .userInitiated, dependency: RemoteDependency = .homeserverOnly) -> SendOptions {
        SendOptions(priority: priority, dependency: dependency, trace: .random())
    }
}

/// Accounts with fixed homeservers.
struct FixedAccounts: AccountEndpoints {
    /// The homeservers.
    let homeservers: [AccountKey: HomeserverURL]

    /// The account's homeserver.
    func homeserver(of account: AccountKey) async -> HomeserverLookup {
        homeservers[account].map(HomeserverLookup.found) ?? .notRegistered
    }
}

/// A registry whose rows a test can make unreadable, as a moment's storage trouble does: each lookup answers the
/// account's homeserver, `notRegistered` for an account it does not hold, or `unreadable` while the test says so.
final class ScriptedRegistry: AccountEndpoints, Sendable {
    /// Whether the registry can be read.
    enum Readability: Sendable {
        /// Lookups answer from the rows.
        case readable
        /// Every lookup answers `unreadable`.
        case unreadable
    }

    /// The rows.
    private let homeservers: [AccountKey: HomeserverURL]
    /// Whether they can be read now.
    private let readability = Mutex(Readability.readable)
    /// How many lookups were made.
    private let lookups = Mutex(0)

    /// A readable registry holding `homeservers`.
    init(homeservers: [AccountKey: HomeserverURL]) {
        self.homeservers = homeservers
    }

    /// Makes the registry readable or not.
    func set(_ readability: Readability) {
        self.readability.withLock { $0 = readability }
    }

    /// The lookups made so far.
    var lookupCount: Int {
        lookups.withLock { $0 }
    }

    /// The account's homeserver, as the registry can answer now.
    func homeserver(of account: AccountKey) async -> HomeserverLookup {
        lookups.withLock { $0 += 1 }
        switch readability.withLock({ $0 }) {
        case .unreadable: return .unreadable
        case .readable: return homeservers[account].map(HomeserverLookup.found) ?? .notRegistered
        }
    }
}

/// Credentials a test changes at will.
final class ScriptedCredentials: CredentialSource, Sendable {
    /// What a new subscription receives first.
    private let subscription: SubscriptionStart
    /// The state.
    private let state = Mutex(CredentialLog())

    /// Credentials with the token `token-0` at the initial generation, whose subscriptions start as
    /// `subscription` says.
    init(subscription: SubscriptionStart = .changesOnly) {
        self.subscription = subscription
    }

    /// What the account can use now; every call is counted.
    func current(for account: AccountKey) async -> CredentialRead {
        state.withLock { state in
            state.reads += 1
            return state.read
        }
    }

    /// Records the rejection and answers the scripted recovery.
    func tokenRejected(_ rejection: TokenRejection) async -> CredentialRecovery {
        state.withLock { state in
            state.rejections.append(rejection)
            return state.recoveries.isEmpty ? .waitForOwner : state.recoveries.removeFirst()
        }
    }

    /// Generation changes from now on, preceded by the last generation announced when the subscriptions
    /// replay.
    func generationChanges(_ account: AccountKey) -> TrackedStream<CredentialGeneration> {
        let changes = TrackedStream<CredentialGeneration>.makeStream()
        let replayed = state.withLock { state -> CredentialGeneration in
            state.subscribers.append(changes.continuation)
            state.subscriptions += 1
            return state.lastAnnounced
        }
        switch subscription {
        case .changesOnly:
            break
        case .replaysLastGeneration:
            changes.continuation.yield(replayed)
        }
        return changes.stream
    }

    /// Replaces the credentials and announces their generation when they carry a token, even an unchanged
    /// one: a credential that becomes readable at the same generation is announced too.
    func set(_ read: CredentialRead) {
        let subscribers = state.withLock { state -> [TrackedStream<CredentialGeneration>.Continuation] in
            state.read = read
            if case .token(_, let generation, _) = read {
                state.lastAnnounced = generation
            }
            return state.subscribers
        }
        if case .token(_, let generation, _) = read {
            subscribers.forEach { $0.yield(generation) }
        }
    }

    /// Scripts the answers to the next rejections.
    func scriptRecoveries(_ recoveries: [CredentialRecovery]) {
        state.withLock { $0.recoveries = recoveries }
    }

    /// The rejections reported so far.
    var rejections: [TokenRejection] {
        state.withLock { $0.rejections }
    }

    /// How many times `current(for:)` was called.
    var reads: Int {
        state.withLock { $0.reads }
    }

    /// How many times `generationChanges(_:)` was called.
    var subscriptions: Int {
        state.withLock { $0.subscriptions }
    }
}

/// What a new subscription to scripted credentials receives first.
enum SubscriptionStart: Sendable {
    /// Nothing: only changes after the subscription, as the `CredentialSource` contract asks.
    case changesOnly
    /// The last generation announced, at once, the way a replaying source behaves.
    case replaysLastGeneration
}

/// The state of scripted credentials.
private struct CredentialLog {
    /// The current read.
    var read = CredentialRead.token(AccessToken("token-0"), .initial, .member)
    /// Recoveries to answer, in order.
    var recoveries: [CredentialRecovery] = []
    /// Rejections seen.
    var rejections: [TokenRejection] = []
    /// Generation subscribers.
    var subscribers: [TrackedStream<CredentialGeneration>.Continuation] = []
    /// Calls of `generationChanges(_:)`.
    var subscriptions = 0
    /// The last generation announced, which a replaying subscription starts with.
    var lastAnnounced = CredentialGeneration.initial
    /// Calls of `current(for:)`.
    var reads = 0
}

/// Runs `body` with a driver of the coordinator's `follow` loop, run as a tracked task over a tracked stream, then
/// ends the loop.
func following<Result: Sendable>(
    _ fixture: CoordinatorFixture, body: (NetworkDriver) async throws -> Result
) async rethrows -> Result {
    let observations = TrackedStream<NetworkObservation>.makeStream()
    let stream = observations.stream
    let loop = fixture.start("test.follow") { await fixture.coordinator.follow(stream) }
    let result = try await body(NetworkDriver(fixture: fixture, network: observations.continuation))
    observations.continuation.finish()
    await loop.value
    return result
}

/// Feeds network observations to a coordinator's `follow` loop and moves its clock, settling each time: an
/// observation is applied (its epoch advanced, its debounce timer registered at the clock's current instant) before
/// the next step, so no change can land after the clock moved.
struct NetworkDriver: Sendable {
    /// The fixture whose coordinator's loop is fed.
    let fixture: CoordinatorFixture
    /// The loop's observations.
    let network: TrackedStream<NetworkObservation>.Continuation

    /// Sends `observation` and returns once the coordinator applied it and everything it set off has reached a wait.
    func observe(_ observation: NetworkObservation) async {
        network.yield(observation)
        await fixture.settle()
    }

    /// Moves the clock by `duration`: every debounce due within it fires in turn.
    func advance(by duration: Duration) async {
        await fixture.advance(by: duration)
    }
}

/// The result of a call that throws `NetworkFailure`, as a value a tracked task returns.
func outcome<Value: Sendable>(_ body: () async throws(NetworkFailure) -> Value) async -> Result<Value, NetworkFailure> {
    do {
        return .success(try await body())
    } catch {
        return .failure(error)
    }
}

/// The failure of a result, or `nil` for a success.
extension Result where Failure == NetworkFailure {
    /// The failure, when the call failed.
    var failure: NetworkFailure? {
        switch self {
        case .success: nil
        case .failure(let failure): failure
        }
    }
}
