import FabricAgentRole
import FabricCore
import FabricRuntime
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The agent's composition root builds one census per episode and hands it to everything it builds (backbone 6.4,
/// CR-W13-70): the request coordinator's in-flight table, single-flight entries, negative cache, admission waiters,
/// deadline watches and clock, its transport's response bodies, and the environment's lease census, all count in
/// `RuntimeEnvironment.resources`.
@Suite(.scratchDirectory)
struct EpisodeCensusTests {
    /// Every counter the episode's coordinator and lease census make is in the environment's census: a coordinator or
    /// lease census built over another census would leave them out; none of them holds anything before the episode runs.
    @Test func episodeEnvironmentCountsItsCoordinatorAndLeasesInItsOwnCensus() async throws {
        // Arrange
        let parts = try await AgentEpisodeFixture.parts(named: "census", time: ManualTimeSource().timeSource)

        // Act
        let environment = try AgentRuntimes.environment(of: parts, safetyPasses: AgentEventFeed())
        let snapshot = environment.resources.snapshot()

        // Assert
        let wired: Set<CensusMeasure> = Set(EpisodeCensusTests.coordinatorAndLeases.map(CensusMeasure.live))
        #expect(Set(snapshot.counts.keys).isSuperset(of: wired))
        #expect(wired.allSatisfy { snapshot[$0] == 0 })
    }

    /// The episode's transport makes its response collectors' body meter in the environment's census when it is built:
    /// `net.responseBody` shows at zero before the episode runs, which a transport built over another census would leave
    /// out (nothing else makes that meter).
    @Test func episodeEnvironmentCountsItsTransportsResponseBodiesInItsOwnCensus() async throws {
        // Arrange
        let parts = try await AgentEpisodeFixture.parts(named: "transport-census", time: ManualTimeSource().timeSource)

        // Act
        let environment = try AgentRuntimes.environment(of: parts, safetyPasses: AgentEventFeed())
        let snapshot = environment.resources.snapshot()

        // Assert
        #expect(snapshot.counts[.heldBytes(CensusName("net.responseBody"))] == 0)
    }

    /// The counters the coordinator (`CoordinatorConfiguration.census`) and the lease census (`LeaseCensus(resources:)`)
    /// make when they are built.
    static let coordinatorAndLeases = [
        CensusName("net.inFlight"), CensusName("net.singleFlight"), CensusName("net.negativeCache"), CensusName("net.admissionWaiters"),
        CensusName("net.deadlineWatches"), CensusName("timers.clockSleepers"), CensusName("leases.tracked"),
    ]
}
