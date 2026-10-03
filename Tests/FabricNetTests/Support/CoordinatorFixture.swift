import FabricAPI
import FabricCore
import FabricNet
import Foundation
import Synchronization

/// A coordinator over a scripted transport, a manual clock, one account and scripted credentials.
struct CoordinatorFixture: Sendable {
    /// The coordinator under test.
    let coordinator: RequestCoordinator
    /// The fake wire.
    let transport: ScriptedTransport
    /// The clock.
    let clock: ManualClock
    /// The credentials.
    let credentials: ScriptedCredentials
    /// The account every account-scoped request uses.
    let account: AccountKey
    /// Its homeserver.
    let homeserver: HomeserverURL

    /// A fixture reading tokens from `credentials` whose transport answers through `responder` and completes
    /// cancellations as `cancellation` says.
    init(
        credentials: ScriptedCredentials = ScriptedCredentials(),
        cancellation: CancellationTiming = .atOnce,
        responder: @escaping @Sendable (TransportRequest) -> ScriptedReply? = { _ in nil }
    ) throws {
        clock = ManualClock()
        transport = ScriptedTransport(cancellation: cancellation, responder: responder)
        self.credentials = credentials
        account = try AccountKey("0123456789abcdef0123456789abcdef")
        homeserver = try HomeserverURL(validating: "https://matrix.fabric.test")
        coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: FixedAccounts(homeservers: [account: homeserver]), credentials: credentials,
                transport: transport, time: clock.timeSource, spill: .memoryOnly))
    }

    /// The account scope.
    var scope: RequestScope { .account(account) }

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
    func generationChanges(_ account: AccountKey) -> AsyncStream<CredentialGeneration> {
        let (stream, continuation) = AsyncStream.makeStream(of: CredentialGeneration.self)
        let replayed = state.withLock { state -> CredentialGeneration in
            state.subscribers.append(continuation)
            return state.lastAnnounced
        }
        switch subscription {
        case .changesOnly:
            break
        case .replaysLastGeneration:
            continuation.yield(replayed)
        }
        return stream
    }

    /// Replaces the credentials and announces their generation when they carry a token, even an unchanged
    /// one: a credential that becomes readable at the same generation is announced too.
    func set(_ read: CredentialRead) {
        let subscribers = state.withLock { state -> [AsyncStream<CredentialGeneration>.Continuation] in
            state.read = read
            if case .token(_, let generation) = read {
                state.lastAnnounced = generation
            }
            return state.subscribers
        }
        if case .token(_, let generation) = read {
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

    /// Waits until at least `count` rejections were reported, giving up after a bounded number of turns. The
    /// coordinator subscribes to generation changes before it reports a rejection, so once a rejection is
    /// seen a credential change can no longer be missed.
    func waitForRejections(atLeast count: Int) async {
        for _ in 0..<100_000 where rejections.count < count {
            await Task.yield()
        }
    }

    /// Waits until `current(for:)` was called at least `count` times, giving up after a bounded number of
    /// turns.
    func waitForReads(atLeast count: Int) async {
        for _ in 0..<100_000 where reads < count {
            await Task.yield()
        }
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
    var read = CredentialRead.token(AccessToken("token-0"), .initial)
    /// Recoveries to answer, in order.
    var recoveries: [CredentialRecovery] = []
    /// Rejections seen.
    var rejections: [TokenRejection] = []
    /// Generation subscribers.
    var subscribers: [AsyncStream<CredentialGeneration>.Continuation] = []
    /// The last generation announced, which a replaying subscription starts with.
    var lastAnnounced = CredentialGeneration.initial
    /// Calls of `current(for:)`.
    var reads = 0
}

/// Runs `body` while `observations` feed the coordinator's `follow` loop, then ends the loop.
func following<Result: Sendable>(
    _ coordinator: RequestCoordinator, body: (AsyncStream<NetworkObservation>.Continuation) async throws -> Result
) async rethrows -> Result {
    let (stream, continuation) = AsyncStream.makeStream(of: NetworkObservation.self)
    async let loop: Void = coordinator.follow(stream)
    let result = try await body(continuation)
    continuation.finish()
    await loop
    return result
}

/// The result of a call that throws `NetworkFailure`, as a value a test can hold in an `async let`.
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
