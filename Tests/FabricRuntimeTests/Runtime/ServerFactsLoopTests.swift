import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// The owner's server facts refresh (ES 1.2.5) over a real account store, a scripted homeserver and a manual time source:
/// it refreshes when it starts (ownership acquisition) and records the facts with a `serverFacts` mark, refreshes after a
/// wake once an hour of awake time passed and not before, refreshes in the app every 6 hours of awake time, writes
/// nothing when a refresh changed nothing, and asks again at a growing pace, capped at 600 s, while a read that failed
/// for a passing reason leaves a fact unknown. The loop runs as a tracked task, so each step settles the source instead of
/// waiting for a signal: once `settle` returns, the loop has handled everything it was given and parked again.
@Suite(.serialized, .scratchDirectory)
struct ServerFactsLoopTests {
    /// The first refresh records `/versions` with the other facts' knowledge, in one commit that marks `serverFacts`.
    @Test func acquisitionRefreshRecordsTheFactsWithAServerFactsMark() async throws {
        try await FactsRig.with(role: .agent) { rig in
            // Arrange
            rig.homeserver.answer(["v1.5"])
            let subscription = rig.feed.subscribe([.serverFacts])

            // Act
            rig.start()
            await rig.time.settle()
            let stored = try await rig.stored()
            let records = subscription.drain()

            // Assert
            guard case .recorded(let facts) = stored else {
                Issue.record("nothing was recorded")
                return
            }
            #expect(facts.versions.map(\.versions) == .known(["v1.5"]))
            #expect(facts.capabilities == .confirmedAbsent)
            #expect(stored.mediaEndpointGeneration == .legacy)
            #expect(records.count == 1)
            #expect(records.allSatisfy { $0.changes.kinds.contains(.serverFacts) })
        }
    }

    /// A wake after an hour of awake time refreshes again and records what changed: the server now advertises v1.11.
    @Test func wakeAfterAnHourOfAwakeTimeRecordsTheNewVersions() async throws {
        try await FactsRig.with(role: .agent) { rig in
            // Arrange
            rig.homeserver.answer(["v1.5"], then: ["v1.5", "v1.11"])
            rig.start()
            await rig.time.settle()

            // Act
            await rig.time.advance(by: ServerFactsSchedule.wakeStaleness)
            rig.conditions.record(.didWake)
            await rig.time.settle()
            let stored = try await rig.stored()
            let requests = rig.homeserver.versionRequests

            // Assert
            #expect(stored.mediaEndpointGeneration == .authenticated)
            #expect(requests == 2)
        }
    }

    /// The app's timer refreshes once 6 hours of awake time passed since the last refresh.
    @Test func appRefreshesAfterSixHoursOfAwakeTime() async throws {
        try await FactsRig.with(role: .app) { rig in
            // Arrange
            rig.homeserver.answer(["v1.5"], then: ["v1.11"])
            rig.start()
            await rig.time.settle()

            // Act
            await rig.time.advance(by: ServerFactsSchedule.appPeriod)
            let stored = try await rig.stored()
            let requests = rig.homeserver.versionRequests

            // Assert
            #expect(stored.mediaEndpointGeneration == .authenticated)
            #expect(requests == 2)
        }
    }

    /// A refresh whose answers equal what is stored commits nothing: the store's commit counter does not move.
    @Test func unchangedRefreshCommitsNothing() async throws {
        try await FactsRig.with(role: .agent) { rig in
            // Arrange
            rig.homeserver.answer(["v1.11"])
            rig.start()
            await rig.time.settle()
            let before = try await rig.commitSeq()

            // Act
            await rig.time.advance(by: ServerFactsSchedule.wakeStaleness)
            rig.conditions.record(.didWake)
            await rig.time.settle()
            let after = try await rig.commitSeq()
            let requests = rig.homeserver.versionRequests

            // Assert
            #expect(requests == 2)
            #expect(after == before)
        }
    }

    /// A wake less than an hour of awake time after the last refresh asks the server nothing and commits nothing (ES 1.2.5,
    /// backbone 9.1): the agent wakes often and must stay idle. Each wake is settled before the next, so the loop has
    /// handled the first (and parked again) before the second arrives; a refresh for either would have sent its request
    /// before the source settled.
    @Test func wakeWithinTheHourOfAwakeTimeSendsNoRequest() async throws {
        try await FactsRig.with(role: .agent) { rig in
            // Arrange
            rig.homeserver.answer(["v1.5"], then: ["v1.5", "v1.11"])
            rig.start()
            await rig.time.settle()
            let before = try await rig.commitSeq()
            await rig.time.advance(by: ServerFactsSchedule.wakeStaleness - .seconds(1))

            // Act
            rig.conditions.record(.didWake)
            await rig.time.settle()
            rig.conditions.record(.didWake)
            await rig.time.settle()
            let requests = rig.homeserver.versionRequests
            let after = try await rig.commitSeq()
            let stored = try await rig.stored()

            // Assert
            #expect(requests == 1)
            #expect(after == before)
            #expect(stored.mediaEndpointGeneration == .legacy)
        }
    }
}

extension ServerFactsLoopTests {
    /// A `/versions` read that fails with a 503 when this process takes the account over is asked again 2 s of awake
    /// time later, in either role, and once it is answered the facts are recorded and nothing more is asked: the loop
    /// does not wait for the 1-hour wake or the 6-hour timer to learn what the server supports.
    @Test(arguments: [LaunchRole.app, .agent])
    func aVersionsReadThatFailedAtStartIsAskedAgainWithinSeconds(role: LaunchRole) async throws {
        try await FactsRig.with(role: role) { rig in
            // Arrange
            rig.homeserver.answer(["v1.11"])
            rig.homeserver.fail(first: 1)
            rig.start()
            await rig.time.settle()
            let afterTheFailure = try await rig.stored()

            // Act
            await rig.time.advance(by: .seconds(2) - .milliseconds(1))
            let beforeTheRetry = rig.homeserver.versionRequests
            await rig.time.advance(by: .milliseconds(1))
            let stored = try await rig.stored()
            let afterTheRetry = rig.homeserver.versionRequests
            await rig.time.advance(by: ServerFactsSchedule.wakeStaleness - .seconds(1))
            let anHourLater = rig.homeserver.versionRequests

            // Assert
            #expect(afterTheFailure.mediaEndpointGeneration != .authenticated)
            #expect(beforeTheRetry == 1)
            #expect(afterTheRetry == 2)
            #expect(stored.mediaEndpointGeneration == .authenticated)
            #expect(anHourLater == 2)
        }
    }

    /// A `/versions` read that keeps failing is asked again at the growing pace and never more often: the gaps between
    /// the requests over 50 minutes of awake time are 2 s, 4 s, 8 s ... 512 s, then 600 s each, in either role.
    @Test(arguments: [LaunchRole.app, .agent])
    func aReadThatKeepsFailingIsAskedAtTheGrowingPaceCappedAtTenMinutes(role: LaunchRole) async throws {
        try await FactsRig.with(role: role) { rig in
            // Arrange
            rig.homeserver.answer(["v1.11"])
            rig.homeserver.fail(first: Int.max)
            rig.start()
            await rig.time.settle()

            // Act
            await rig.time.advance(by: .seconds(3_000))
            let times = rig.homeserver.versionRequestTimes
            let gaps = zip(times.dropFirst(), times).map { $0 - $1 }

            // Assert
            let expected: [Duration] = [2, 4, 8, 16, 32, 64, 128, 256, 512, 600, 600, 600].map { .seconds($0) }
            #expect(gaps == expected)
        }
    }
}

/// A real account store with the `edge` module, its writer and readers, a scripted homeserver and a manual time source,
/// and the loop under test running as a tracked task of the source that the rig cancels at the end.
private final class FactsRig: Sendable {
    /// The account.
    let account: AccountKey
    /// The clocks the test moves and the activity it settles.
    let time = ManualTimeSource()
    /// The scripted homeserver.
    let homeserver: VersionsHomeserver
    /// The process's wakes.
    let conditions = ProcessConditions()
    /// The writer's feed.
    let feed = ChangeFeed()
    /// The loop's liveness.
    let liveness = LivenessReporter(loop: ServerFactsLoop.name)
    /// The writer.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// The process's role.
    let role: LaunchRole
    /// The running loop.
    private let running = TaskBox()

    /// A rig over a fresh store for a process of `role`.
    private init(role: LaunchRole) async throws {
        self.role = role
        homeserver = VersionsHomeserver(time: time.timeSource)
        account = try AccountKey("0123456789abcdef0123456789abcdef")
        let store = StoreLocation(root: FabricPaths(root: try TestScratch.newFolder(named: "facts")), account: account)
        let modules = try AccountComposition.accountModules()
        _ = try AccountStoreFile.create(store, modules: modules, creator: .app)
        let keys = FixtureSealingKey()
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: keys, feed: feed)
        readers = try ReaderPool(store: store, connections: ReaderCount(1), profile: .host, sealing: keys)
    }

    /// Runs `body` with a rig for `role`, then stops the loop and releases the writer.
    static func with(role: LaunchRole, _ body: (FactsRig) async throws -> Void) async throws {
        let rig = try await FactsRig(role: role)
        do {
            try await body(rig)
        } catch {
            await rig.stop()
            throw error
        }
        await rig.stop()
    }

    /// Starts the loop as the owner's composition does.
    func start() {
        let source = time.timeSource
        let parts = ServerFactsLoopParts(
            account: account, facts: ServerFactsJob(sender: homeserver), writer: writer, readers: readers, role: role, conditions: conditions,
            time: source, context: { CommitContext(attention: .none, now: source.continuousNow, receivedAt: source.continuousNow) })
        let liveness = liveness
        running.set(time.activity.root("test.serverFacts") { _ = try? await ServerFactsLoop(parts: parts).run(liveness: liveness) })
    }

    /// Cancels the loop, waits for it and releases the writer.
    func stop() async {
        await running.cancelAndWait()
        await writer.release()
    }

    /// The stored facts.
    func stored() async throws -> StoredServerFacts {
        try await readers.read { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }.value
    }

    /// The store's commit counter.
    func commitSeq() async throws -> Int64 {
        try await readers.read { snapshot throws(StoreFailure) in try snapshot.storeMeta().commitSeq.value }.value
    }
}

/// The loop's task, set once and cancelled at the end.
private final class TaskBox: Sendable {
    /// The task.
    private let task = Mutex<Task<Void, Never>?>(nil)

    /// Holds `running`.
    func set(_ running: Task<Void, Never>) {
        task.withLock { $0 = running }
    }

    /// Cancels the task and waits for it to end.
    func cancelAndWait() async {
        guard let running = task.withLock({ $0 }) else {
            return
        }
        running.cancel()
        await running.value
    }
}

/// A homeserver that answers `/versions` from a script (the first list once, then the second for every later request,
/// after failing the first `fail(first:)` requests with a 503) and does not serve anything else (`M_UNRECOGNIZED`), so
/// the other facts are confirmed absent and settled.
private final class VersionsHomeserver: RequestSender {
    /// The script and the count.
    private let state = Mutex(VersionsScript())
    /// The clocks its answers are stamped on.
    private let time: TimeSource

    /// A server with nothing scripted, stamping answers on `time`.
    init(time: TimeSource) {
        self.time = time
    }

    /// Answers every `/versions` request with `versions`.
    func answer(_ versions: [String]) {
        answer(versions, then: versions)
    }

    /// Answers the first `/versions` request with `first` and every later one with `later`.
    func answer(_ first: [String], then later: [String]) {
        state.withLock { $0 = VersionsScript(first: first, later: later, failures: $0.failures, answered: $0.answered, times: $0.times) }
    }

    /// Fails the first `count` `/versions` requests with a 503 before the script answers.
    func fail(first count: Int) {
        state.withLock { $0.failures = count }
    }

    /// The number of `/versions` requests so far.
    var versionRequests: Int {
        state.withLock { $0.times.count }
    }

    /// When each `/versions` request arrived, on the continuous clock.
    var versionRequestTimes: [ContinuousClock.Instant] {
        state.withLock { $0.times }
    }

    /// Answers `/versions` from the script; anything else is not served.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        guard endpoint.target == "/_matrix/client/versions" else {
            throw .rejected(.unrecognized, status: 404)
        }
        let now = time.continuousNow
        let answer = state.withLock { script -> [String]? in
            script.times.append(now)
            guard script.failures == 0 else {
                script.failures -= 1
                return nil
            }
            script.answered += 1
            return script.answered == 1 ? script.first : script.later
        }
        guard let versions = answer else {
            throw .serverUnavailable(status: 503)
        }
        let body = Array(#"{"versions":[\#(versions.map { "\"\($0)\"" }.joined(separator: ","))]}"#.utf8)
        do throws(ResponseDecodingError) {
            let value = try E.decode(HTTPResponse(status: 200, body: .memory(body)))
            return Received(value: value, receivedAt: time.continuousNow, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.trace, attempt: 1))
        } catch {
            throw .protocolViolation(error)
        }
    }

    /// The same as `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}

/// What `VersionsHomeserver` answers and how often it was asked.
private struct VersionsScript: Sendable {
    /// The first answer.
    var first: [String] = []
    /// Every later answer.
    var later: [String] = []
    /// The `/versions` requests still to fail with a 503.
    var failures = 0
    /// The `/versions` requests answered from the script.
    var answered = 0
    /// When each `/versions` request arrived.
    var times: [ContinuousClock.Instant] = []
}
