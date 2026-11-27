import FabricTestScratchTesting
import Foundation
import Testing

/// Runner steps that met a passing moment as a failure (`scripts/acceptance/test_kit_steps.py`): an action that meets no
/// window waits up to 5 s for the next one on a lit screen and is not asked again on a locked one, a press or a select
/// asks again for a missing target up to 10 s, gives the app 10 s to answer and never sends it twice, a press of an
/// element found again before each try meets it where the windows list it at that try (gate 87), a read is never
/// asked again, a derived copy bundle.sh refuses to sign is removed so no later run reuses it, and the commit a row
/// quotes for its copy comes only from the record of that copy's own build. The module runs in the system's Python,
/// isolated and without writing bytecode, and must run exactly its number of checks, so a check that stopped being
/// discovered fails too.
@Suite(.scratchDirectory)
struct AcceptanceStepWaitsTests {
    /// The number of checks `test_kit_steps.py` holds.
    static let checks = 20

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
