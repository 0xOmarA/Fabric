import FabricAPI
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Synchronization
import Testing

/// The engine's transactions begin at its injected continuous clock's instant (backbone 3.7, CR-W6-4): attention
/// recency and a ring's time since receipt are judged against `CommitContext.now`, so after a jump of the process clock
/// (a machine sleep in a test host) a batch must begin at the jumped instant, never at the system clock behind it.
@Suite(.scratchDirectory)
struct SyncEngineClockTests {
    /// A batch applied an hour of process time after the clock's start begins exactly an hour after it, and the
    /// context source is asked for the facts at that instant.
    @Test func batchTransactionBeginsAtTheInjectedClocksInstant() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s1")))
        let clock = ImmediateClock()
        let time = clock.timeSource
        let start = time.continuousNow
        try await clock.sleep(until: clock.now.advanced(by: .seconds(3_600)), tolerance: nil)
        let beginnings = InstantLog()
        let contexts = CommitContextSource { now in
            beginnings.append(now)
            return .none
        }

        // Act
        _ = try await local.run(observer: LoopObserver(), time: time, contexts: contexts) {
            !beginnings.instants.isEmpty
        }

        // Assert
        #expect(beginnings.instants.first.map { start.duration(to: $0) } == .seconds(3_600))
    }

    /// A continuity loss the engine runs an hour of process time after the clock's start (a stored position written
    /// under another live filter) commits exactly an hour after it.
    @Test func continuityLossCommitBeginsAtTheInjectedClocksInstant() async throws {
        // Arrange
        let probe = ContextProbe()
        let local = try await LocalEngine.make(probes: [probe])
        try await local.storePosition(token: "old", epoch: 4, digest: Array(repeating: 7, count: 32))
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "fresh")))
        local.server.answer(since: "fresh", with: .body(SyntheticSync.response(nextBatch: "fresh")))
        let clock = ImmediateClock()
        let time = clock.timeSource
        let start = time.continuousNow
        try await clock.sleep(until: clock.now.advanced(by: .seconds(3_600)), tolerance: nil)

        // Act
        _ = try await local.run(observer: LoopObserver(), time: time) {
            !probe.jobBeginnings(of: Self.continuityLoss).isEmpty
        }

        // Assert
        #expect(probe.jobBeginnings(of: Self.continuityLoss).map { start.duration(to: $0) } == [.seconds(3_600)])
    }

    /// A joined room the skeleton after a continuity loss leaves out, which `/joined_rooms` no longer lists, is left
    /// in a commit that begins an hour after the clock's start when the process clock moved an hour.
    @Test func joinedRoomsReconciliationCommitBeginsAtTheInjectedClocksInstant() async throws {
        // Arrange
        let probe = ContextProbe()
        let local = try await LocalEngine.make(probes: [probe])
        let me = LocalEngine.me.rawValue
        let room = "!gone:example.org"
        let joined = SyntheticSync.room(
            room, state: SyntheticSync.baseState(room: room, creator: me, encrypted: false) + [SyntheticSync.ownJoin(of: room, user: me)], timeline: [])
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [joined])))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s1")))
        try await local.sync { snapshot throws(StoreFailure) in try CatchUpScript.position(snapshot) == "s1" }
        try await local.storePosition(token: "s1", epoch: 1, digest: Array(repeating: 7, count: 32))
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "fresh")))
        local.server.answer(since: "fresh", with: .body(SyntheticSync.response(nextBatch: "fresh")))
        local.server.answerJoinedRooms([])
        let clock = ImmediateClock()
        let time = clock.timeSource
        let start = time.continuousNow
        try await clock.sleep(until: clock.now.advanced(by: .seconds(3_600)), tolerance: nil)

        // Act
        _ = try await local.run(observer: LoopObserver(), time: time) {
            !probe.jobBeginnings(of: Self.joinedRoomsReconciliation).isEmpty
        }

        // Assert
        #expect(probe.jobBeginnings(of: Self.joinedRoomsReconciliation).map { start.duration(to: $0) } == [.seconds(3_600)])
    }

    /// Every bootstrap commit of a room fetched an hour of process time after the clock's start begins exactly an
    /// hour after it.
    @Test func bootstrapCommitsBeginAtTheInjectedClocksInstant() async throws {
        // Arrange
        let probe = ContextProbe()
        let local = try await LocalEngine.make(probes: [probe])
        let me = LocalEngine.me.rawValue
        let room = "!boot:example.org"
        let state = SyntheticSync.baseState(room: room, creator: me, encrypted: false) + [SyntheticSync.ownJoin(of: room, user: me)]
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [SyntheticSync.room(room, state: state, timeline: [])])))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s1")))
        try await local.sync { snapshot throws(StoreFailure) in try CatchUpScript.position(snapshot) == "s1" }
        local.server.answerChunk(of: room, with: SyntheticSync.room(room, state: state, timeline: [SyntheticSync.message("$b1", sender: me, body: "hello")]))
        let clock = ImmediateClock()
        let time = clock.timeSource
        let start = time.continuousNow
        try await clock.sleep(until: clock.now.advanced(by: .seconds(3_600)), tolerance: nil)

        // Act
        let report = try await BootstrapJob(parts: local.parts(time: time), stop: SyncStopSwitch()).drain()

        // Assert
        #expect(report.rooms == 1)
        #expect(Set(probe.jobBeginnings(of: Self.bootstrap).map { start.duration(to: $0) }) == [.seconds(3_600)])
    }

    /// The continuity-loss job's commits.
    private static let continuityLoss = JobName("sync.continuityLoss")
    /// The joined-room reconciliation's commits.
    private static let joinedRoomsReconciliation = JobName("sync.joinedRoomsReconciliation")
    /// The bootstrap job's commits.
    private static let bootstrap = JobName("bootstrap")
}

/// The instants a context source was asked for, in order.
private final class InstantLog: Sendable {
    /// The instants.
    private let log = Mutex<[ContinuousClock.Instant]>([])

    /// Records an instant.
    func append(_ instant: ContinuousClock.Instant) {
        log.withLock { $0.append(instant) }
    }

    /// The instants so far.
    var instants: [ContinuousClock.Instant] {
        log.withLock { $0 }
    }
}
