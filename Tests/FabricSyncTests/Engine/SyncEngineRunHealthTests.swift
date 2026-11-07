import FabricAPI
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
import Testing

/// The health each sync engine run reports (DC 6.3; CR-W13-164, CR-W13-169). The account runtime builds a new engine
/// for every run of the lease (a watchdog restart, a loop restarted after `sessionEnded` or `storageUnavailable`) but
/// keeps one observer state for the lease (`AccountFreshness`, the watchdog), so a run reports its health from scratch
/// and says `healthy` once it has indexed a server answer, before any of its units commits. Over the scripted server
/// and the store's manual clock (`LocalEngine`), so each run's reports are exactly the script's.
@Suite(.scratchDirectory)
struct SyncEngineRunHealthTests {
    /// A run whose three requests are answered 503 reports `serverTrouble` and is stopped before an answer; the next
    /// run, a new engine over the same store, reports `healthy` as soon as its first answer is indexed, before its first
    /// committed unit and the response's `live`, although it never failed itself.
    @Test func runAfterOneThatLeftServerTroubleReportsHealthyOnceItsFirstAnswerIsIndexed() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        try await local.apply(through: "s1")
        let loaded = try await SyncEngineFreshnessTests.commit(of: local)
        let unavailable = ScriptedSyncAnswer.failure(.serverUnavailable(status: 503))
        local.server.enqueue([unavailable, unavailable, unavailable])
        let log = RunReportLog()
        try await local.apply(through: "s1", observer: log, sleeps: .wake)
        let afterTroubledRun = log.reports
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2")))

        // Act
        try await local.apply(through: "s2", observer: log)

        // Assert
        #expect(afterTroubledRun == [.freshness(.catchingUp(since: loaded)), .health(.serverTrouble)])
        #expect(
            Array(log.reports.dropFirst(afterTroubledRun.count)) == [
                .freshness(.catchingUp(since: loaded)), .health(.healthy), .committed(index: 0), .freshness(.live),
            ])
    }

    /// Connection failures that return at once back the engine off blocked offline, and however many come it reports
    /// no health: whether the homeserver is reachable is the coordinator's connectivity (ES 1.3.7), which the lease
    /// shows. Five fast refusals, then an answer: the run reports `offline`, then only `healthy`, the catch-up of the
    /// answer after the backoffs' minutes and `live`.
    @Test func fastConnectionFailuresReportOfflineButNoServerHealth() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        try await local.apply(through: "s1")
        let loaded = try await SyncEngineFreshnessTests.commit(of: local)
        let refused = ScriptedSyncAnswer.failure(.connectivity(.refused))
        local.server.enqueue([refused, refused, refused, refused, refused, .body(SyntheticSync.response(nextBatch: "s2"))])
        let log = RunReportLog()

        // Act
        try await local.apply(through: "s2", observer: log, sleeps: .wake)

        // Assert
        #expect(
            log.reports == [
                .freshness(.catchingUp(since: loaded)), .freshness(.offline), .health(.healthy), .freshness(.catchingUp(since: loaded)),
                .committed(index: 0), .freshness(.live),
            ])
    }
}

/// One report of a sync engine, as `RunReportLog` keeps it.
enum RunReport: Sendable, Equatable {
    /// The stream's freshness.
    case freshness(StreamFreshness)
    /// The engine's health.
    case health(SyncHealth)
    /// A unit of a response committed.
    case committed(index: Int)
}

/// Records the engine's freshness, health and committed units in order, across runs; ignores everything else.
final class RunReportLog: SyncObserver {
    /// The reports so far.
    private let recorded = Mutex<[RunReport]>([])

    /// Nothing recorded yet.
    init() {}

    /// Ignored.
    func activity(_ activity: SyncActivity) {}

    /// Records a committed unit.
    func progressed(_ progress: SyncProgress) {
        if case .segmentCommitted(let index, _) = progress {
            recorded.withLock { $0.append(.committed(index: index)) }
        }
    }

    /// Records the health.
    func health(_ health: SyncHealth) {
        recorded.withLock { $0.append(.health(health)) }
    }

    /// Records the freshness.
    func freshness(_ freshness: StreamFreshness) {
        recorded.withLock { $0.append(.freshness(freshness)) }
    }

    /// The reports, in order.
    var reports: [RunReport] {
        recorded.withLock { $0 }
    }
}
