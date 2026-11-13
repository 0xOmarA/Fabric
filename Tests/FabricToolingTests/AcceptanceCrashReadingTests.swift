import FabricTestScratchTesting
import Foundation
import Testing

/// The acceptance runner's reading of crashes (`scripts/acceptance/test_kit_crash.py`): a test copy's crash file and
/// macOS's crash report for the row's identity each become the row's failure "the app crashed" with the crash's top
/// frames (Fabric's code, not the handler or the Swift runtime's trap), a death the files leave unexplained waits for
/// macOS's report only when the row did not pass, only a Problem Reporter window that was not on screen before the row
/// counts as the row's, and a planted crash reaches every launch only when the run asks for it. The module runs in the
/// system's Python, isolated and without writing bytecode, and must run exactly its number of checks.
@Suite(.scratchDirectory)
struct AcceptanceCrashReadingTests {
    /// The number of checks `test_kit_crash.py` holds.
    static let checks = 7

    /// Every check passes, and the module ran as many checks as it holds.
    @Test func crashReadingChecksPassEveryCheck() async throws {
        // Arrange
        let folder = Tooling.repositoryRoot.appending(path: "scripts/acceptance", directoryHint: .isDirectory).path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"), arguments: ["-I", "-B", "-m", "unittest", "discover", "-s", folder, "-t", folder, "-p", "test_kit_crash.py"])

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(result.standardError.contains("\nRan \(Self.checks) tests in "), "\(result.standardError)")
    }
}
