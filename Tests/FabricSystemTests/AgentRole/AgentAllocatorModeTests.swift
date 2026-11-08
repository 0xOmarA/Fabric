import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Every host a system test starts in the agent role runs in the system allocator's space-efficient mode, as launchd
/// starts the shipped agent from its plist (PN 1.15). Why the agent must (platform fact F-PN33) is a figure, not a gate:
/// `AgentAllocatorModeReportTests` writes what the two modes keep of freed memory into the release report.
@Suite(.scratchDirectory)
struct AgentAllocatorModeTests {
    /// A host started in the agent role gets the launch-agent plist's environment (`MallocSpaceEfficient=1`) beside
    /// its temporary folder, so BB-A22 and every other footprint measured on a host standing in for the agent
    /// measures the agent's allocator mode; a host in the app role keeps the default mode, as the app does.
    @Test
    func hostsInTheAgentRoleStartInTheAgentsAllocatorMode() throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "host-environment")

        // Act
        let agent = try SystemHost.environment(role: .agent, folder: folder)
        let app = try SystemHost.environment(role: .app, folder: folder)

        // Assert
        #expect(agent == ["MallocSpaceEfficient": "1", "TMPDIR": folder.path(percentEncoded: false)])
        #expect(app == ["TMPDIR": folder.path(percentEncoded: false)])
    }
}
