import FabricTestScratchTesting
import Foundation
import Testing

/// The acceptance runner's guard against macOS's background-activity notice (`scripts/acceptance/test_kit_background.py`):
/// every row of an instance runs its copy of the app at one path per instance and identity; the runner executes the
/// copy's `launchctl` commands for its agent job and refuses any but the instance's own (another process, label, job
/// file, program or Mach service), asking the runner on every launch but one that loads its own agent job (E4's Dock
/// step), which only an unloaded instance job allows; and a row's clean-up fails when the log shows the notice presented for the row's
/// path after a quit that left the agent running. The module runs in the system's Python, isolated and without writing
/// bytecode, and must run exactly its number of checks, so a check that stopped being discovered fails too.
@Suite(.scratchDirectory)
struct AcceptanceBackgroundNoticeTests {
    /// The number of checks `test_kit_background.py` holds.
    static let checks = 23

    /// Every check passes, and the module ran as many checks as it holds.
    @Test func backgroundNoticeChecksPassEveryCheck() async throws {
        // Arrange
        let folder = Tooling.repositoryRoot.appending(path: "scripts/acceptance", directoryHint: .isDirectory).path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"), arguments: ["-I", "-B", "-m", "unittest", "discover", "-s", folder, "-t", folder, "-p", "test_kit_background.py"])

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(result.standardError.contains("\nRan \(Self.checks) tests in "), "\(result.standardError)")
    }
}
