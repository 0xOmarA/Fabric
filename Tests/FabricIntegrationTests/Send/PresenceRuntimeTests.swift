import FabricAPI
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// `sync.setPresence` through the production runtime (`ProcessRuntime` over tuwunel; DC 5.6, 6.3 step 2, 6.5, 12.1
/// `sync.presence`; PLAN section 0 capability rule): the command the settings write to the account's inbox is imported
/// by the account's owner, whose `sync.presence` intent, registered by the owner's own assembly, publishes the choice
/// as one `PUT /presence/{userId}/status`. The choice also rides on the app's `/sync` requests, bootstrap chunks
/// included, as `set_presence`, so tuwunel's answer alone cannot show that the intent ran: the proxy's record of that
/// `PUT` is the oracle of the intent, tuwunel's `GET /presence/{userId}/status` the oracle of what the user looks like.
///
/// tuwunel sets the requesting device's presence from every `/sync` (F-PN9), and a request carries the choice of the
/// snapshot it was planned from. So each test decides which `/sync` requests reach tuwunel after the choice: the
/// stream's continuations never do (the proxy swallows them), and the skeleton and bootstrap chunks reach it either
/// all before the choice (once the account's sync settled) or only when the test lets them go.
@Suite(.serialized, .scratchDirectory)
struct PresenceRuntimeTests {
    /// Choosing `unavailable` once the account's sync settled sends exactly one presence `PUT` with the account's own
    /// token, answered 200, leaves no live `sync.presence` intent behind, and tuwunel then reports the user
    /// `unavailable`. Every wait is an event: the proxy's black hole and finished log, and the owner's commits.
    ///
    /// The test never moves the scenario's clocks, and the swallowed continuation keeps the work from going idle, so
    /// a `PUT` that failed transiently would leave its intent asleep on its retry timer for good: the settlement wait
    /// then fails the test at once (`PresenceRuntimeWaitFailure.retrying`). One that failed for good is dropped like a
    /// sent one (`PublishPresenceKind.failing`), so the wait returns `.gone` and the `PUT` and server expectations fail.
    @Test
    func chosenPresenceSubmittedToTheRuntimeIsPutToTuwunel() async throws {
        try await RuntimeScenario.with { scenario in
            // Arrange
            let device = try await scenario.signIn("presence")
            try await scenario.swallowContinuations()
            let runtime = try scenario.processRuntime()
            let running = Task { await runtime.run() }
            let owner = try await scenario.owner(of: device, in: runtime)
            try await scenario.syncSettled(owner)

            // Act
            let choice = try Command(SetPresenceCommand(presence: .unavailable), lane: .independent, origin: .ui)
            _ = try await owner.submitter.submit(choice)
            let settled = try await scenario.presenceIntentSettled(IntentID(choice.id), choosing: .unavailable, owner)
            let answered = try await scenario.finishedPresencePuts(by: device)
            let puts = try await scenario.presencePuts(by: device)
            let server = try await scenario.presence(of: device)
            let syncsAfter = try await scenario.proxy.log().filter { $0.path == RuntimeScenario.syncPath && $0.index > (answered.last?.index ?? 0) }
            await runtime.quit(.terminating)
            await running.value

            // Assert
            #expect(settled == .gone)
            #expect(answered.map(\.status) == [200])
            #expect(puts.count == 1)
            #expect(server == "unavailable", "the /sync requests after the PUT carried set_presence \(syncsAfter.map { $0.query["set_presence"] ?? "none" })")
        }
    }

    /// How long the proxy holds a skeleton or bootstrap chunk on its virtual clock: until the test advances it.
    private static let held = Duration.seconds(60)
}

extension RuntimeScenario {
    /// The proxy match of a `/sync` without `since`: the skeleton and the bootstrap chunks.
    static let initialSync = ProxyMatch(path: "^" + NSRegularExpression.escapedPattern(for: syncPath) + "$", since: .absent)

    /// Makes the proxy swallow every `/sync` continuation: none reaches tuwunel, so none sets the device's presence,
    /// and the stream waits on the first one.
    func swallowContinuations() async throws {
        _ = try await proxy.addRule(Self.continuation, .blackHole)
    }

    /// Waits until no `/sync` of the account reaches tuwunel any more: the stream waits on a swallowed continuation
    /// (`swallowContinuations`), which it sends only after the skeleton committed, every skeleton and chunk request
    /// was answered and the bootstrap plan has no room left to fetch. Each part is an event: the proxy's black hole,
    /// the proxy finishing every initial `/sync` it logged, and the owner's commits showing the plan done.
    func syncSettled(_ owner: AccountRuntime) async throws {
        try await proxy.awaitPending(.blackHoles, .atLeast(1))
        _ = try await proxy.finishedLog { $0.path == Self.syncPath && $0.query["since"] == nil }
        let readers = owner.readers
        let feed = owner.feed
        let done = await PendingWaits.shared.awaiting("the account's bootstrap plan is done") {
            await CommitWait.until(feed: feed) { () async -> Result<Bool, StoreFailure>? in
                do throws(StoreFailure) {
                    let finished = try await readers.read { snapshot throws(StoreFailure) -> Bool in
                        let pending = try BootstrapPlanStore.pending(limit: 1, in: snapshot)
                        let inFlight = try BootstrapPlanStore.hasInFlight(in: snapshot)
                        return pending.isEmpty && !inFlight
                    }.value
                    return finished ? .success(true) : nil
                } catch {
                    return .failure(error)
                }
            }
        }
        guard try done?.get() == true else {
            throw PresenceRuntimeWaitFailure.feedEnded("the account's bootstrap plan is done")
        }
    }

    /// Waits until the store holds `choice` as the user's chosen presence (the import of its command writes it with the
    /// command's `sync.presence` intent) and `owner` has no live `sync.presence` intent left, read at the owner's commits;
    /// returns how the command's intent `intent` settled (`.gone` once its row is deleted, as it is when its `PUT` was
    /// answered or failed for good). An intent that backs off never settles, since the test never moves `clocks` and the
    /// swallowed continuation keeps the work from going idle, so the wait races a retry watch (`endingAtRetry(_:at:_:)`)
    /// and fails at once with `PresenceRuntimeWaitFailure.retrying` when the `PUT` failed transiently.
    func presenceIntentSettled(_ intent: IntentID, choosing choice: OwnPresence, _ owner: AccountRuntime) async throws -> IntentSettlement {
        let what = "the presence intent settles"
        let readers = owner.readers
        let feed = owner.feed
        return try await endingAtRetry(what, at: feed) {
            let settled = await PendingWaits.shared.awaiting(what) {
                await CommitWait.until(feed: feed) { () async -> Result<IntentSettlement, StoreFailure>? in
                    do throws(StoreFailure) {
                        return try await readers.read { snapshot throws(StoreFailure) -> IntentSettlement? in
                            guard try PresenceOutbox.chosen(in: snapshot) == choice,
                                try snapshot.query(LiveIntentsOfKind.live, PublishPresenceKind.id.rawValue).isEmpty
                            else {
                                return nil
                            }
                            switch try IntentRecords.header(of: intent, in: snapshot) {
                            case .found(let header): return IntentSettlement(header.state)
                            case .noRow: return .gone
                            }
                        }.value.map { .success($0) }
                    } catch {
                        return .failure(error)
                    }
                }
            }
            guard let settled else {
                throw PresenceRuntimeWaitFailure.feedEnded(what)
            }
            return try settled.get()
        }
    }

    /// Runs `wait` against a watch of the runtime's intent engines: when, at a commit of `feed` once the work has reached
    /// its next waits (`Activity.quiescent()`, which returns while requests are on the wire, the swallowed continuation
    /// among them), an intent sleeps its retry timer (`work.intent.retryTimer`), the call ends at once with
    /// `PresenceRuntimeWaitFailure.retrying`, the way `SendOwner`'s send waits end. The presence test expects no retry and
    /// never moves `clocks`, so nothing else would end `wait` before the runner's watchdog. A watch that ends at idle or
    /// cancelled leaves `wait` to decide; whichever side decides, the other is cancelled.
    private func endingAtRetry<Value: Sendable>(
        _ what: String, at feed: ChangeFeed, _ wait: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        let clocks = self.clocks
        let ended = await withTaskGroup(of: PresenceRetryRace<Value>.self, returning: PresenceRetryRace<Value>.self) { group in
            group.addTask {
                do {
                    return .ended(.success(try await wait()))
                } catch {
                    return .ended(.failure(error))
                }
            }
            group.addTask {
                do throws(CommitWaitFailure<Never>) {
                    return .retrying(
                        try await CommitWait.until(feed: feed, idle: clocks.activity) { () async throws(Never) -> Duration? in
                            await clocks.activity.quiescent()
                            return Self.retryDelay(on: clocks)
                        })
                } catch {
                    return .quiet
                }
            }
            while let next = await group.next() {
                switch next {
                case .quiet:
                    continue
                case .ended, .retrying:
                    group.cancelAll()
                    return next
                }
            }
            return .quiet
        }
        switch ended {
        case .ended(.success(let value)):
            return value
        case .ended(.failure(let failure)):
            throw failure
        case .retrying(let delay):
            throw PresenceRuntimeWaitFailure.retrying(what, after: delay)
        case .quiet:
            throw EngineCommitWaitFailure.stoppedWaiting(what)
        }
    }

    /// How far `clocks` must move to wake the first intent retry timer asleep on them (`work.intent.retryTimer`), `nil`
    /// when none sleeps. The sync engine's request deadlines sleep on the same clocks, so only that label counts.
    private static func retryDelay(on clocks: TestTimeSource) -> Duration? {
        clocks.sleepers.first { $0.label == "work.intent.retryTimer" }.map { sleeper in
            sleeper.deadline - clocks.clock(of: sleeper.clock).now.offset
        }
    }

    /// The rooms `device`'s user has joined, as tuwunel lists them.
    func joinedRooms(of device: RuntimeDevice) async throws -> [RoomId] {
        let path = "/_matrix/client/v3/joined_rooms"
        return try await server.request(RawAdminRequest(method: .get, path: path), as: device.user)
            .requiring(status: 200..<300, path: path).document().root.decode([String].self, at: "joined_rooms").map { try RoomId($0) }
    }

    /// `device`'s user's presence as tuwunel reports it to that user, read straight from the server.
    func presence(of device: RuntimeDevice) async throws -> String {
        let path = GetPresence(userId: device.user.userID).target
        return try await server.request(RawAdminRequest(method: .get, path: path), as: device.user)
            .requiring(status: 200..<300, path: path).document().root.decode(String.self, at: "presence")
    }

    /// The `PUT /presence/{userId}/status` requests of `device` that reached the server through the proxy with its own
    /// access token, finished or not.
    func presencePuts(by device: RuntimeDevice) async throws -> [ProxyLogEntry] {
        let path = GetPresence(userId: device.user.userID).target.removingPercentEncoding
        return try await proxy.log().filter {
            $0.method == "PUT" && $0.path.removingPercentEncoding == path && $0.accessToken == device.user.accessToken
        }
    }

    /// The entries of `presencePuts(by:)`, each once the proxy finished it; read after the presence intent settled, so
    /// every `PUT` it sent is logged.
    func finishedPresencePuts(by device: RuntimeDevice) async throws -> [ProxyLogEntry] {
        let path = GetPresence(userId: device.user.userID).target.removingPercentEncoding
        let token = device.user.accessToken
        return try await proxy.finishedLog { $0.method == "PUT" && $0.path.removingPercentEncoding == path && $0.accessToken == token }
    }
}

/// Why a wait of the presence runtime test ended without what it waited for.
enum PresenceRuntimeWaitFailure: Error {
    /// The owner's change feed ended before the store showed `what`.
    case feedEnded(String)
    /// An intent of the runtime sleeps its retry timer, due after this much more of the scenario's clocks, which the
    /// test never moves: the wait for `what` would otherwise last until the runner's watchdog.
    case retrying(String, after: Duration)
}

/// How one side of `RuntimeScenario.endingAtRetry(_:at:_:)` ended.
private enum PresenceRetryRace<Value: Sendable>: Sendable {
    /// The wait ended so.
    case ended(Result<Value, any Error>)
    /// An intent sleeps its retry timer, due after this much more of the scenario's clocks.
    case retrying(Duration)
    /// The watch ended without finding one (idle, or cancelled): the wait decides.
    case quiet
}
