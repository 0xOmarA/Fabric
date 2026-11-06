import FabricAgentAccess
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricRuntime
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The host's agent-access server over the production composition (agent access 2.6, 17.3): a catalog that fails its
/// invariants (5.8) leaves the server off with `accessFailed` naming the catalog, never `accessListening`, and returns
/// at once, while the host's runtime goes on running and answering its control lines.
@Suite(.scratchDirectory)
struct HostAgentAccessServerTests {
    /// A catalog with every production tool twice fails 5.8: the server reports `accessFailed` and returns; the runtime
    /// still answers `status` afterwards.
    @Test func catalogFailingItsChecksLeavesTheServerOffAndTheHostRunning() async throws {
        // Arrange
        let host = try await ComposedHost.build(named: "catalog-fails", ["--host-role", "agent", "--clock", "manual"])
        let running = try await host.running()
        let access = ProcessAccess(initial: running.runtime)
        let failing = AccessCatalog.productionEntries + AccessCatalog.productionEntries

        // Act
        await HostAgentAccessServer.run(
            port: .anyFree, rates: .standard, catalog: failing, environment: host.environment, access: access, demand: HostDemand(),
            output: HostOutput(sink: host.lines))
        let status = await running.send("status")
        await running.quit()

        // Assert
        let failed = host.lines.events(named: "accessFailed")
        #expect(failed.count == 1)
        guard case .string(let reason)? = failed.first?[member: "reason"] else {
            Issue.record("accessFailed carried no reason: \(failed)")
            return
        }
        #expect(reason.hasPrefix("catalog: "))
        #expect(host.lines.events(named: "accessListening").isEmpty)
        #expect(status[member: "ok"] == true)
    }
}
