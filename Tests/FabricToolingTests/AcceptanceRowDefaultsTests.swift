import FabricTestScratchTesting
import Foundation
import Testing

/// A row starts from clean settings (`kit.clear_defaults`, checked by `scripts/acceptance/test_kit_defaults.py`): the
/// runner deletes the user defaults of the copy's own identity before the row's first launch, so a value one row wrote
/// (Settings' last pane) is gone at the next row's start; only an instance identity or the notification test identity is
/// cleared, the owner's identities and every other domain are refused by name, and nothing but that domain is touched.
/// The module runs in the system's Python, isolated and without writing bytecode, and must run exactly its number of
/// checks, so a check that stopped being discovered fails too.
@Suite(.scratchDirectory)
struct AcceptanceRowDefaultsTests {
    /// The number of checks `test_kit_defaults.py` holds.
    static let checks = 3

    /// Every check passes, and the module ran as many checks as it holds.
    @Test func rowDefaultsChecksPassEveryCheck() async throws {
        // Arrange
        let folder = Tooling.repositoryRoot.appending(path: "scripts/acceptance", directoryHint: .isDirectory).path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"), arguments: ["-I", "-B", "-m", "unittest", "discover", "-s", folder, "-t", folder, "-p", "test_kit_defaults.py"])

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(result.standardError.contains("\nRan \(Self.checks) tests in "), "\(result.standardError)")
    }
}
