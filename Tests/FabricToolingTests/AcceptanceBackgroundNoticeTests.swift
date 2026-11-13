import FabricTestScratchTesting
import Foundation
import Testing

/// The acceptance runner's guard against macOS's background-activity notice (`scripts/acceptance/test_kit_background.py`):
/// every row of an instance runs its copy of the app at one path per instance and identity, since macOS presents the
/// notice once for each app path it records, and the runner names a run whose app quit while the agent running then
/// ran on for 30 s or more on a path no earlier run met that on. The module runs in the system's Python, isolated and
/// without writing bytecode, and must run exactly its number of checks, so a check that stopped being discovered fails
/// too.
@Suite(.scratchDirectory)
struct AcceptanceBackgroundNoticeTests {
    /// The number of checks `test_kit_background.py` holds.
    static let checks = 7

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
