import FabricTestScratchTesting
import Foundation
import Testing

/// The runner's one outside driver process (`scripts/acceptance/test_kit_driver.py`): every call of a run goes to one
/// `axdrive serve` process with its own settings, so macOS checks its Accessibility trust once; a process that answers it
/// is not trusted is replaced at its start (the shell is still told when none is), one whose call was refused is replaced
/// for the next call; a call that hangs ends that
/// process, one that ended (during a call or between calls) is replaced at the next call, the runner's release ends it,
/// and FABRIC_DRIVER_SPAWN=1 starts a process per call as before. The module runs in the system's Python, isolated and
/// without writing bytecode, and must run exactly its number of checks, so a check that stopped being discovered fails too.
@Suite(.scratchDirectory)
struct AcceptanceDriverServerTests {
    /// The number of checks `test_kit_driver.py` holds.
    static let checks = 9

    /// Every check passes, and the module ran as many checks as it holds.
    @Test func driverServerChecksPassEveryCheck() async throws {
        // Arrange
        let folder = Tooling.repositoryRoot.appending(path: "scripts/acceptance", directoryHint: .isDirectory).path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"), arguments: ["-I", "-B", "-m", "unittest", "discover", "-s", folder, "-t", folder, "-p", "test_kit_driver.py"])

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(result.standardError.contains("\nRan \(Self.checks) tests in "), "\(result.standardError)")
    }
}
