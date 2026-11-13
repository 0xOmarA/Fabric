import FabricTestScratchTesting
import Foundation
import Testing

/// The judge of row A12 (`scripts/acceptance/rows_first_contact.py`, checked by `test_first_contact.py`): an empty map
/// that gains its first entries or loses its last is no difference of its own, while each entry is judged by itself;
/// of the app's one account-data entry (`app.fabric.rollback_markers`) only this Mac's key may come or change and only
/// the key of a device the server no longer lists may go; an older build's per-device marker may only be emptied; any
/// other new account-data type still fails. The module runs in the system's Python, isolated and without writing
/// bytecode, and must run exactly its number of checks, so a check that stopped being discovered fails too.
@Suite(.scratchDirectory)
struct AcceptanceFirstContactJudgeTests {
    /// The number of checks `test_first_contact.py` holds.
    static let checks = 9

    /// Every check passes, and the module ran as many checks as it holds.
    @Test func firstContactJudgePassesEveryCheck() async throws {
        // Arrange
        let folder = Tooling.repositoryRoot.appending(path: "scripts/acceptance", directoryHint: .isDirectory).path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"), arguments: ["-I", "-B", "-m", "unittest", "discover", "-s", folder, "-t", folder, "-p", "test_first_contact.py"])

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(result.standardError.contains("\nRan \(Self.checks) tests in "), "\(result.standardError)")
    }
}
