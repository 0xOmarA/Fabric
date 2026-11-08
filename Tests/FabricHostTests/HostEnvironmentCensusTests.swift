import FabricCore
@testable import FabricHostKit
import FabricRuntime
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The test host's composition root builds one census and hands it to its request coordinator, its transport and the
/// runtime's environment (backbone 6.4, CR-W13-70), so the host's `RuntimeEnvironment.resources` holds the coordinator's
/// counters, the transport's response-body meter and the lease census's counters.
@Suite(.scratchDirectory)
struct HostEnvironmentCensusTests {
    /// A host environment built from its command line counts its coordinator and its lease census in the runtime's census,
    /// none of them holding anything before the runtime runs.
    @Test func hostEnvironmentCountsItsCoordinatorAndLeasesInTheRuntimeCensus() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "host-census")
        let options = try HostOptions.parse(["--host-role", "agent", "--root", root.path(percentEncoded: false)])
        let output = HostOutput()

        // Act
        let environment = try await HostEnvironment.build(options, platform: .process(options, output: output), output: output)
        let snapshot = environment.runtime.resources.snapshot()

        // Assert
        let wired = Set(Self.coordinatorAndLeases.map(CensusMeasure.live))
        #expect(Set(snapshot.counts.keys).isSuperset(of: wired))
        #expect(wired.allSatisfy { snapshot[$0] == 0 })
    }

    /// The host's transport makes its response collectors' body meter in the runtime's census when it is built:
    /// `net.responseBody` shows at zero before the runtime runs, which a transport built over another census would leave
    /// out (nothing else makes that meter).
    @Test func hostEnvironmentCountsItsTransportsResponseBodiesInTheRuntimeCensus() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "host-transport-census")
        let options = try HostOptions.parse(["--host-role", "agent", "--root", root.path(percentEncoded: false)])
        let output = HostOutput()

        // Act
        let environment = try await HostEnvironment.build(options, platform: .process(options, output: output), output: output)
        let snapshot = environment.runtime.resources.snapshot()

        // Assert
        #expect(snapshot.counts[.heldBytes(CensusName("net.responseBody"))] == 0)
    }

    /// The counters the coordinator and the lease census make when they are built.
    static let coordinatorAndLeases = [
        CensusName("net.inFlight"), CensusName("net.singleFlight"), CensusName("net.negativeCache"), CensusName("net.admissionWaiters"),
        CensusName("net.deadlineWatches"), CensusName("timers.clockSleepers"), CensusName("leases.tracked"),
    ]
}
