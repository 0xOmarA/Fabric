import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// The owner's server facts refresh (ES 1.2.5) over a real account store, a scripted homeserver and a manual awake clock:
/// it refreshes when it starts (ownership acquisition) and records the facts with a `serverFacts` mark, refreshes after a
/// wake once an hour of awake time passed and not before, refreshes in the app every 6 hours of awake time, and writes
/// nothing when a refresh changed nothing.
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(1)))
struct ServerFactsLoopTests {
    /// The first refresh records `/versions` with the other facts' knowledge, in one commit that marks `serverFacts`.
    @Test func acquisitionRefreshRecordsTheFactsWithAServerFactsMark() async throws {
        try await FactsRig.with(role: .agent) { rig in
            // Arrange
            rig.homeserver.answer(["v1.5"])
            let subscription = rig.feed.subscribe([.serverFacts])

            // Act
            rig.start()
            await rig.liveness.waitForProgress(beyond: 0)
            let stored = try await rig.stored()
            let records = subscription.drain()

            // Assert
            guard case .recorded(let facts) = stored else {
                Issue.record("nothing was recorded")
                return
            }
            #expect(facts.versions.map(\.versions) == .known(["v1.5"]))
            #expect(facts.capabilities == .unknown(.notYetLoaded))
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
            await rig.liveness.waitForProgress(beyond: 0)

            // Act
            rig.clock.advance(by: ServerFactsSchedule.wakeStaleness)
            rig.conditions.record(.didWake)
            await rig.liveness.waitForProgress(beyond: 1)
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
            await rig.liveness.waitForProgress(beyond: 0)
            await rig.clock.waitForSleepers(1)

            // Act
            rig.clock.advance(by: ServerFactsSchedule.appPeriod)
            await rig.liveness.waitForProgress(beyond: 1)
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
            await rig.liveness.waitForProgress(beyond: 0)
            let before = try await rig.commitSeq()

            // Act
            rig.clock.advance(by: ServerFactsSchedule.wakeStaleness)
            rig.conditions.record(.didWake)
            await rig.liveness.waitForProgress(beyond: 1)
            let after = try await rig.commitSeq()
            let requests = rig.homeserver.versionRequests

            // Assert
            #expect(requests == 2)
            #expect(after == before)
        }
    }

    /// A wake less than an hour of awake time after the last refresh asks the server nothing and commits nothing (ES 1.2.5,
    /// backbone 9.1): the agent wakes often and must stay idle. The loop handles triggers one at a time, so once it read
    /// its clock for a second wake it finished with the first; a refresh for the first would have sent its request and
    /// read the clock again before that.
    @Test func wakeWithinTheHourOfAwakeTimeSendsNoRequest() async throws {
        try await FactsRig.with(role: .agent) { rig in
            // Arrange
            rig.homeserver.answer(["v1.5"], then: ["v1.5", "v1.11"])
            rig.start()
            await rig.liveness.waitForProgress(beyond: 0)
            let before = try await rig.commitSeq()
            let idle = rig.awake.reads
            rig.clock.advance(by: ServerFactsSchedule.wakeStaleness - .seconds(1))

            // Act
            rig.conditions.record(.didWake)
            await rig.awake.waitForReads(beyond: idle)
            rig.conditions.record(.didWake)
            await rig.awake.waitForReads(beyond: idle + 1)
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

/// A real account store with the `edge` module, its writer and readers, a scripted homeserver and a manual awake clock,
/// and the loop under test running in a task the rig cancels at the end.
private final class FactsRig: Sendable {
    /// The account.
    let account: AccountKey
    /// The scripted homeserver.
    let homeserver = VersionsHomeserver()
    /// The awake clock the test moves.
    let clock = ManualClock()
    /// The same clock as the loop reads it, counting its readings.
    let awake: CountingClock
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
        awake = CountingClock(clock)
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
        let parts = ServerFactsLoopParts(
            account: account, facts: ServerFactsJob(sender: homeserver), writer: writer, readers: readers, role: role, conditions: conditions,
            awake: awake, context: { CommitContext(attention: .none, now: ContinuousClock.now, receivedAt: ContinuousClock.now) })
        let liveness = liveness
        running.set(Task { try? await ServerFactsLoop(parts: parts).run(liveness: liveness) })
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

/// A manual clock that counts how often its time is read, so a test can tell the loop considered a trigger even when
/// considering it does nothing else.
private final class CountingClock: Clock, Sendable {
    /// The clock it reads.
    private let manual: ManualClock
    /// The readings so far.
    private let count = Mutex(0)
    /// Woken by every reading.
    private let signal = WakeSignal()

    /// A counting view of `manual`.
    init(_ manual: ManualClock) {
        self.manual = manual
    }

    /// The manual clock's instant, counted.
    var now: ManualClock.Instant {
        let instant = manual.now
        count.withLock { $0 += 1 }
        signal.notify()
        return instant
    }

    /// The manual clock's resolution.
    var minimumResolution: Duration { manual.minimumResolution }

    /// The readings so far.
    var reads: Int {
        count.withLock { $0 }
    }

    /// Parks on the manual clock.
    func sleep(until deadline: ManualClock.Instant, tolerance: Duration?) async throws {
        try await manual.sleep(until: deadline, tolerance: tolerance)
    }

    /// Returns once more than `readings` readings were made, or the calling task is cancelled.
    func waitForReads(beyond readings: Int) async {
        while !Task.isCancelled {
            let generation = signal.generation
            if reads > readings {
                return
            }
            await signal.wait(since: generation)
        }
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

/// A homeserver that answers `/versions` from a script (the first list once, then the second for every later request)
/// and has no path for anything else, so the other facts keep what was known.
private final class VersionsHomeserver: RequestSender {
    /// The script and the count.
    private let state = Mutex(VersionsScript())

    /// A server with nothing scripted.
    init() {}

    /// Answers every `/versions` request with `versions`.
    func answer(_ versions: [String]) {
        answer(versions, then: versions)
    }

    /// Answers the first `/versions` request with `first` and every later one with `later`.
    func answer(_ first: [String], then later: [String]) {
        state.withLock { $0 = VersionsScript(first: first, later: later, requests: $0.requests) }
    }

    /// The number of `/versions` requests so far.
    var versionRequests: Int {
        state.withLock { $0.requests }
    }

    /// Answers `/versions` from the script; anything else has no path.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        guard endpoint.target == "/_matrix/client/versions" else {
            throw .connectivity(.noPath)
        }
        let versions = state.withLock { script -> [String] in
            script.requests += 1
            return script.requests == 1 ? script.first : script.later
        }
        let body = Array(#"{"versions":[\#(versions.map { "\"\($0)\"" }.joined(separator: ","))]}"#.utf8)
        do throws(ResponseDecodingError) {
            let value = try E.decode(HTTPResponse(status: 200, body: .memory(body)))
            return Received(value: value, receivedAt: ContinuousClock.now, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.trace, attempt: 1))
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
    /// The `/versions` requests so far.
    var requests = 0
}
