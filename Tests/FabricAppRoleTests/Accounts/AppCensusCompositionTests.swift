import FabricAccount
import FabricAppRole
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import Testing

/// The app's composition root counts in one census, `AppSystem.census` (backbone 6.4, CR-W13-70): `AppProcess` gives it
/// to the request coordinator and to `RuntimeEnvironment.resources`, and an account's surface builds its change feed,
/// the feed every window model subscribes to, over it.
@MainActor
@Suite(.scratchDirectory)
struct AppCensusCompositionTests {
    /// The opened process's environment and an opened surface's feed count in the system's census, where the
    /// coordinator's counters, the lease census and the surface's reader connections show; no lease is held before the
    /// runtime runs.
    @Test func processAndSurfaceCountInTheSystemCensus() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn()
        let process = try await AppProcess.open(scene.system)
        let row = try #require(await process.ownableAccounts().first { $0.key == account.key })

        // Act
        let opening = await AccountSurface.open(row, process: process)
        let snapshot = scene.system.census.snapshot()

        // Assert
        guard case .opened(let surface) = opening else {
            Issue.record("the surface did not open: \(opening)")
            return
        }
        #expect(process.environment.resources === scene.system.census)
        #expect(surface.feed.census === scene.system.census)
        #expect(Set(snapshot.counts.keys).isSuperset(of: Self.coordinatorAndLeases.map(CensusMeasure.live)))
        #expect(snapshot[.live(CensusName("sqlite.connections"))] == RuntimeRole.app.readerCount.value)
        #expect(snapshot[.live(CensusName("leases.tracked"))] == 0)
    }

    /// The counters the coordinator and the lease census make when they are built.
    static let coordinatorAndLeases = [
        CensusName("net.inFlight"), CensusName("net.singleFlight"), CensusName("net.negativeCache"), CensusName("net.admissionWaiters"),
        CensusName("net.deadlineWatches"), CensusName("timers.clockSleepers"), CensusName("leases.tracked"),
    ]
}
