import FabricTestScratchTesting
import Foundation
import Testing

/// The acceptance runner's shared first-run step (`scripts/acceptance/test_first_run.py`): after every sign-in the
/// step skips the first-run pages by pressing each page's own skip only once it is drawn and enabled, never the
/// disabled Back every page carries, and fails within one bound of a page's title when the page never offers its skip,
/// naming the page's buttons. The module runs in the system's Python, isolated and without writing bytecode, and must
/// run exactly its number of checks, so a check that stopped being discovered fails too.
@Suite(.scratchDirectory)
struct AcceptanceFirstRunStepTests {
    /// The number of checks `test_first_run.py` holds.
    static let checks = 7

    /// Every check passes, and the module ran as many checks as it holds.
    @Test func firstRunStepChecksPassEveryCheck() async throws {
        // Arrange
        let folder = Tooling.repositoryRoot.appending(path: "scripts/acceptance", directoryHint: .isDirectory).path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"), arguments: ["-I", "-B", "-m", "unittest", "discover", "-s", folder, "-t", folder, "-p", "test_first_run.py"])

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(result.standardError.contains("\nRan \(Self.checks) tests in "), "\(result.standardError)")
    }
}
