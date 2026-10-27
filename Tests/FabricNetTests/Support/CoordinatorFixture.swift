import FabricAPI
import FabricCore
import FabricNet
import Foundation
import Synchronization
import Testing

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

    /// Waits until exactly one exchange is on the wire with `count` callers attached, so identical reads have
    /// all joined it before the test answers it; gives up after a bounded number of turns.
    func waitForJoinedCallers(_ count: Int) async {
        for _ in 0..<100_000 where !(coordinator.exchangesInFlight == 1 && coordinator.callersInFlight == count) {
            await Task.yield()
        }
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
    var read = CredentialRead.token(AccessToken("token-0"), .initial, .member)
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

/// Runs `body` with a driver of the coordinator's `follow` loop, then ends the loop.
func following<Result: Sendable>(
    _ fixture: CoordinatorFixture, body: (NetworkDriver) async throws -> Result
) async rethrows -> Result {
    let (stream, continuation) = AsyncStream.makeStream(of: NetworkObservation.self)
    async let loop: Void = fixture.coordinator.follow(stream)
    let result = try await body(NetworkDriver(coordinator: fixture.coordinator, clock: fixture.clock, network: continuation))
    continuation.finish()
    await loop
    return result
}

/// Feeds network observations to a coordinator's `follow` loop and moves its clock, waiting each time on the
/// coordinator's `networkFollowProgress` rather than on a count of scheduler turns: an observation applied
/// after the clock moved would start its debounce late, and the next change could then cancel it.
struct NetworkDriver: Sendable {
    /// The coordinator whose loop is fed.
    let coordinator: RequestCoordinator
    /// Its clock.
    let clock: ManualClock
    /// The loop's observations.
    let network: AsyncStream<NetworkObservation>.Continuation

    /// Sends `observation` and returns once the coordinator applied it: a wake once its epoch advanced, a
    /// path change once its debounce timer started at the clock's current instant.
    func observe(_ observation: NetworkObservation) async {
        let before = await coordinator.networkFollowProgress.observationsApplied
        network.yield(observation)
        await waitFor("the coordinator applies \(observation)") {
            await coordinator.networkFollowProgress.observationsApplied > before
        }
    }

    /// Moves the clock in steps; after each, lets woken work run and waits until a debounce whose settle time
    /// passed has advanced the epoch.
    func advance(by duration: Duration, step: Duration) async {
        var moved = Duration.zero
        while moved < duration {
            let next = min(step, duration - moved)
            clock.advance(by: next)
            moved += next
            await settle()
            await waitFor("the due epoch debounce fires") {
                await coordinator.networkFollowProgress.debounce != .due
            }
        }
    }

    /// Yields until `condition` holds, recording an issue named `what` when it still does not after a bounded
    /// number of turns, so a coordinator that never catches up fails the test instead of hanging it.
    private func waitFor(_ what: String, _ condition: () async -> Bool) async {
        for _ in 0..<100_000 {
            if await condition() {
                return
            }
            await Task.yield()
        }
        Issue.record("gave up waiting: \(what)")
    }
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
