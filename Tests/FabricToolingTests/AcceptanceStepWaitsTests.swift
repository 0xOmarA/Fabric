import FabricTestScratchTesting
import Foundation
import Testing

/// Two runner steps that met a passing moment as a failure (`scripts/acceptance/test_kit_steps.py`): an action that meets no
/// window waits up to 5 s for the next one on a lit screen and is not asked again on a locked one, a read is never asked
/// again, and a derived copy bundle.sh refuses to sign is removed so no later run reuses it. The module runs in the
/// system's Python, isolated and without writing bytecode, and must run exactly its number of checks, so a check that
/// stopped being discovered fails too.
@Suite(.scratchDirectory)
struct AcceptanceStepWaitsTests {
    /// The number of checks `test_kit_steps.py` holds.
    static let checks = 6

    /// Every check passes, and the module ran as many checks as it holds.
    @Test func stepWaitChecksPassEveryCheck() async throws {
        // Arrange
        let folder = Tooling.repositoryRoot.appending(path: "scripts/acceptance", directoryHint: .isDirectory).path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"), arguments: ["-I", "-B", "-m", "unittest", "discover", "-s", folder, "-t", folder, "-p", "test_kit_steps.py"])

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(result.standardError.contains("\nRan \(Self.checks) tests in "), "\(result.standardError)")
    }
}
