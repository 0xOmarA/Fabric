import FabricTestScratchTesting
import Foundation
import Testing

/// The acceptance driver's build (`kit.build_driver`, checked by `scripts/acceptance/test_kit_build.py`): runs of one
/// checkout that start together compile it once, under a lock file beside the binary, and the binary appears only
/// whole, renamed into place from the compiler's output, so no run executes a half-written file; a fresh binary is not
/// compiled again and a newer source is. The module runs in the system's Python, isolated and without writing bytecode,
/// and must run exactly its number of checks, so a check that stopped being discovered fails too.
@Suite(.scratchDirectory)
struct AcceptanceDriverBuildTests {
    /// The number of checks `test_kit_build.py` holds.
    static let checks = 3

    /// Every check passes, and the module ran as many checks as it holds.
    @Test func driverBuildChecksPassEveryCheck() async throws {
        // Arrange
        let folder = Tooling.repositoryRoot.appending(path: "scripts/acceptance", directoryHint: .isDirectory).path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"), arguments: ["-I", "-B", "-m", "unittest", "discover", "-s", folder, "-t", folder, "-p", "test_kit_build.py"])

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(result.standardError.contains("\nRan \(Self.checks) tests in "), "\(result.standardError)")
    }
}
