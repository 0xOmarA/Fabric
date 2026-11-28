import FabricTestScratchTesting
import Foundation
import Testing

/// A run that ends without finishing leaves no agent job loaded (`scripts/acceptance/test_kit_guard.py`): SIGTERM, SIGHUP
/// and SIGINT run the runner's clean-up, and for SIGKILL or a crash the instance's guard boots the job out within two
/// seconds and ends; a guard whose instance is taken again exits without acting, a runner refused an instance in use leaves
/// the holder's job, processes and folder alone, and nothing but an instance's agent label is ever guarded. The module
/// runs in the system's Python, isolated and without writing bytecode, and must run exactly its number of checks, so a
/// check that stopped being discovered fails too.
@Suite(.scratchDirectory)
struct AcceptanceInstanceGuardTests {
    /// The number of checks `test_kit_guard.py` holds.
    static let checks = 7

    /// Every check passes, and the module ran as many checks as it holds.
    @Test func instanceGuardChecksPassEveryCheck() async throws {
        // Arrange
        let folder = Tooling.repositoryRoot.appending(path: "scripts/acceptance", directoryHint: .isDirectory).path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"), arguments: ["-I", "-B", "-m", "unittest", "discover", "-s", folder, "-t", folder, "-p", "test_kit_guard.py"])

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(result.standardError.contains("\nRan \(Self.checks) tests in "), "\(result.standardError)")
    }
}
