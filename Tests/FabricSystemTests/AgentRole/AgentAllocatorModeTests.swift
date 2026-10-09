import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The agent runs in the system allocator's space-efficient mode (PN 1.15): why it must (platform fact F-PN33) and
/// that every host a system test starts in the agent role does, as launchd starts the shipped agent from its plist.
@Suite(.serialized, .scratchDirectory)
struct AgentAllocatorModeTests {
    /// F-PN33, checked on the running macOS: a process that allocates 16 MB in 2,000-byte blocks and frees them keeps
    /// more than 12 MB of them in its footprint in the allocator's default mode (`MallocSpaceEfficient=0`, whatever the
    /// test process runs with; 16.0 MB measured on macOS 27.0.1), and less than 2 MB in the mode the plist selects
    /// (0.1 MB measured). The default mode is tuned for apps and
    /// keeps freed blocks for later allocations of their size; a catch-up frees tens of megabytes of transient
    /// structures of many sizes, which is why the agent's plist selects the space-efficient mode. Weaker oracle: a
    /// Python child of the test environment, whose blocks over 512 bytes come from the system allocator.
    @Test(.timeLimit(.minutes(2)))
    func freedMemoryLeavesTheFootprintOnlyInTheSpaceEfficientMode() throws {
        // Arrange
        let probe = HarnessEnvironment.current.peersDirectory.appending(path: "platform/allocator_probe.py", directoryHint: .notDirectory)

        // Act
        let standard = try AllocatorProbe.run(probe, environment: ["MallocSpaceEfficient": "0"])
        let spaceEfficient = try AllocatorProbe.run(probe, environment: try AgentLaunchEnvironment.variables())

        // Assert
        #expect(standard.held - standard.before > 12_000_000, "default mode: \(standard)")
        #expect(spaceEfficient.held - spaceEfficient.before > 12_000_000, "space-efficient mode: \(spaceEfficient)")
        #expect(standard.kept > 12_000_000, "default mode: \(standard)")
        #expect(spaceEfficient.kept < 2_000_000, "space-efficient mode: \(spaceEfficient)")
    }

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

/// Runs `Tests/Peers/platform/allocator_probe.py` and reads its three footprint readings.
private enum AllocatorProbe {
    /// The readings of one run of the probe with `environment` added to the test process's own.
    static func run(_ probe: URL, environment: [String: String]) throws -> AllocatorReadings {
        let outcome = try ToolRun.run(
            HarnessEnvironment.current.python.path(percentEncoded: false), ["-I", probe.path(percentEncoded: false)],
            environment: environment.merging(["PYTHONDONTWRITEBYTECODE": "1"]) { _, new in new })
        let fields = outcome.standardOutput.split(whereSeparator: \.isWhitespace).compactMap { Int64($0) }
        guard outcome.status == 0, fields.count == 3 else {
            throw HarnessFailure.malformed(what: "allocator probe output", reason: outcome.standardOutput + outcome.standardError)
        }
        return AllocatorReadings(before: fields[0], held: fields[1], after: fields[2])
    }
}

/// The probe's footprint readings, in bytes.
private struct AllocatorReadings: CustomStringConvertible {
    /// Before the blocks were allocated.
    let before: Int64
    /// With the blocks held.
    let held: Int64
    /// After every block was freed.
    let after: Int64

    /// How much of the freed memory stayed in the footprint.
    var kept: Int64 { after - before }

    /// The readings, for failure messages.
    var description: String { "before \(before), held \(held), after \(after) bytes" }
}
