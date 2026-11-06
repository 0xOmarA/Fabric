import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// F-PN33 on the running macOS as release-report figures (PN 1.15; owner decision 18, docs/TESTING.md rules 3 and 4):
/// what a process that allocates 16 MB in 2,000-byte blocks and frees them keeps in its footprint in the allocator's
/// default mode (`MallocSpaceEfficient=0`; 16.0 MB measured on macOS 27.0.1) and in the space-efficient mode the agent's
/// plist selects (0.1 MB measured). The default mode is tuned for apps and keeps freed blocks for later allocations of
/// their size; a catch-up frees tens of megabytes of transient structures of many sizes, which is why the agent's plist
/// selects the other mode. Footprint readings depend on the allocator and the machine, so they never gate: this
/// replaces the deleted `AgentAllocatorModeTests/freedMemoryLeavesTheFootprintOnlyInTheSpaceEfficientMode`, and the
/// run fails only when the probe does not run or prints no readings. Weaker oracle: a Python child of the test
/// environment, whose blocks over 512 bytes come from the system allocator. Only `scripts/test.sh report` runs it.
@Suite(.scratchDirectory, .reportRun)
struct AgentAllocatorModeReportTests {
    /// The freed memory each mode keeps, one figure per mode.
    @Test func freedMemoryKeptInEachAllocatorModeReport() throws {
        // Arrange
        let probe = HarnessEnvironment.current.peersDirectory.appending(path: "platform/allocator_probe.py", directoryHint: .notDirectory)

        // Act
        let standard = try AllocatorProbe.run(probe, environment: ["MallocSpaceEfficient": "0"])
        let spaceEfficient = try AllocatorProbe.run(probe, environment: try AgentLaunchEnvironment.variables())

        // Assert
        try ReportRun.record(try ReportFigure(scenario: "agent.allocator.defaultModeKeeps", unit: .bytes, samples: [standard.kept]))
        try ReportRun.record(
            try ReportFigure(
                scenario: "agent.allocator.spaceEfficientModeKeeps", unit: .bytes, samples: [spaceEfficient.kept],
                target: FigureTarget(.median, limit: 2_000_000)))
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
private struct AllocatorReadings {
    /// Before the blocks were allocated.
    let before: Int64
    /// With the blocks held.
    let held: Int64
    /// After every block was freed.
    let after: Int64

    /// How much of the freed memory stayed in the footprint.
    var kept: Int64 { after - before }
}
