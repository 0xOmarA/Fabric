import FabricAPI
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
import Testing

/// The stream freshness the sync engine reports (DC 6.3, STARTUP-06; CR-W13-164): `neverLoaded` until the skeleton
/// commits, `catchingUp` from the start of a run over a loaded store until its first answer is applied and while a
/// response after a gap is applied, `live` once any response is applied in full (the immediate request after an
/// acquisition included, not only a long poll), and `offline` when its requests find no usable path. Over the scripted
/// server and the store's manual clock (`LocalEngine`), so each run's reports are exactly the script's.
@Suite(.scratchDirectory)
struct SyncEngineFreshnessTests {
    /// A store nothing was ever loaded into reads `neverLoaded` before the skeleton, `catchingUp` while it is applied
    /// (its window is unobserved) and `live` once it is.
    @Test func newStoreIsNeverLoadedThenCatchingUpThroughTheSkeletonAndLiveOnceApplied() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        let before = try await Self.commit(of: local)
        let log = FreshnessLog()

        // Act
        try await local.apply(through: "s1", observer: log)

        // Assert
        #expect(log.reports == [.neverLoaded, .catchingUp(since: before), .live])
    }

    /// A new run over a loaded store (an acquisition, or the watchdog's restart) reads `catchingUp` since the store's
    /// commit before it has heard from the server: its first request is parked and nothing else is reported.
    @Test func loadedStoreIsCatchingUpFromTheRunsStartBeforeItsFirstAnswer() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        try await local.apply(through: "s1")
        let loaded = try await Self.commit(of: local)
        let log = FreshnessLog()

        // Act
        try await local.apply(through: "s1", observer: log)

        // Assert
        #expect(log.reports == [.catchingUp(since: loaded)])
    }

    /// The immediate request after an acquisition (`timeout=0`, not a long poll) makes the stream `live` once its answer
    /// is applied: a caught-up account does not wait for its first long poll to return to stop catching up.
    @Test func firstAnswerOfARunIsLiveOnceAppliedThoughItIsNoLongPoll() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        try await local.apply(through: "s1")
        let loaded = try await Self.commit(of: local)
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2")))
        let log = FreshnessLog()

        // Act
        try await local.apply(through: "s2", observer: log)

        // Assert
        #expect(local.server.requests.map(\.serverTimeout) == [.zero, .seconds(30), .zero, .seconds(30)])
        #expect(log.reports == [.catchingUp(since: loaded), .live])
    }

    /// Requests that keep failing at once for want of a path back off as `offline`; the answer after the backoff is a
    /// catch-up of this run (its window is unobserved) and the stream is `live` once it is applied.
    @Test func requestsWithoutAPathAreOfflineUntilAnAnswerIsApplied() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        try await local.apply(through: "s1")
        let loaded = try await Self.commit(of: local)
        let noPath = ScriptedSyncAnswer.failure(.connectivity(.noPath))
        local.server.enqueue([noPath, noPath, noPath, .body(SyntheticSync.response(nextBatch: "s2"))])
        let log = FreshnessLog()

        // Act
        try await local.apply(through: "s2", observer: log, sleeps: .wake)

        // Assert
        #expect(log.reports == [.catchingUp(since: loaded), .offline, .catchingUp(since: loaded), .live])
    }

    /// The store's latest commit.
    static func commit(of local: LocalEngine) async throws -> CommitSeq {
        try await local.readers.read { _ throws(StoreFailure) in () }.version.commitSeq
    }
}

/// Records the engine's freshness reports in order; ignores everything else it reports.
final class FreshnessLog: SyncObserver {
    /// The reports so far.
    private let recorded = Mutex<[StreamFreshness]>([])

    /// Nothing recorded yet.
    init() {}

    /// Ignored.
    func activity(_ activity: SyncActivity) {}

    /// Ignored.
    func progressed(_ progress: SyncProgress) {}

    /// Ignored.
    func health(_ health: SyncHealth) {}

    /// Records the freshness.
    func freshness(_ freshness: StreamFreshness) {
        recorded.withLock { $0.append(freshness) }
    }

    /// The freshness reports, in order.
    var reports: [StreamFreshness] {
        recorded.withLock { $0 }
    }
}
