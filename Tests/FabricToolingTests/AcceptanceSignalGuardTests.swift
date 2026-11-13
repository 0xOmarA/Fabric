import FabricTestScratchTesting
import Foundation
import Testing

/// The acceptance runner's guards on signalling processes (`scripts/acceptance/test_kit_signals.py`): a pid of -1, 0
/// or 1 is never signalled, a clean-up refuses an empty folder, `/`, the runner's root, the working directory, a folder
/// outside an instance and a symlink out of one, it signals nothing when a target runs something outside the folder or
/// there are more targets than the ceiling, SIGKILL reaches only processes the runner recorded, and the in-app driver
/// (`axdrive --in-app`) names a process only as an argument and signals none, even for a pid of -1, and a row's own
/// signal (`Row.signal`) and adoption (`Row.adopt`) reach only the row's own processes inside its folder. On 2026-11-13 a
/// launch macOS refused reported pid -1 and `os.kill(-1, SIGTERM)` ended the owner's session. The module sends signals
/// only to sleepers it starts; it must run exactly its number of checks, so a check that stopped being discovered fails.
@Suite(.scratchDirectory)
struct AcceptanceSignalGuardTests {
    /// Every check of the module passes, and it ran as many checks as it holds.
    @Test func everySignalGuardHolds() async throws {
        // Arrange
        let folder = Tooling.repositoryRoot.appending(path: "scripts/acceptance", directoryHint: .isDirectory).path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"), arguments: ["-I", "-B", "-m", "unittest", "discover", "-s", folder, "-p", "test_kit_signals.py"])

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(result.standardError.contains("\nRan 20 tests in "), "\(result.standardError)")
    }
}
