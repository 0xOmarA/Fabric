import FabricAPI
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
import Testing

/// The health each sync engine run reports (DC 6.3; CR-W13-164). The account runtime builds a new engine for every run
/// of the lease (a watchdog restart, a loop restarted after `sessionEnded` or `storageUnavailable`) but keeps one
/// observer state for the lease (`AccountFreshness`, the watchdog), so a run reports its health from scratch and says
/// `healthy` at the first unit of a server answer it commits. Over the scripted server and the store's manual clock
/// (`LocalEngine`), so each run's reports are exactly the script's.
@Suite(.scratchDirectory)
struct SyncEngineRunHealthTests {
    /// A run whose three requests reach no answer reports `serverUnreachable` and is stopped before an answer; the next
    /// run, a new engine over the same store, reports `healthy` right after its first committed unit, before the
    /// response's `live`, although it never failed itself.
    @Test func runAfterOneThatLeftTheServerUnreachableReportsHealthyAtItsFirstCommittedUnit() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        try await local.apply(through: "s1")
        let loaded = try await SyncEngineFreshnessTests.commit(of: local)
        let unavailable = ScriptedSyncAnswer.failure(.serverUnavailable(status: 503))
        local.server.enqueue([unavailable, unavailable, unavailable])
        let log = RunReportLog()
        try await local.apply(through: "s1", observer: log, sleeps: .wake)
        let afterUnreachableRun = log.reports
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2")))

        // Act
        try await local.apply(through: "s2", observer: log)

        // Assert
        #expect(afterUnreachableRun == [.freshness(.catchingUp(since: loaded)), .health(.serverUnreachable)])
        #expect(
            Array(log.reports.dropFirst(afterUnreachableRun.count)) == [
                .freshness(.catchingUp(since: loaded)), .committed(index: 0), .health(.healthy), .freshness(.live),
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
