import FabricTestScratchTesting
import Foundation
import Testing

/// The rows' one other client (`scripts/acceptance/test_nio_peers.py`): what a matrix-nio device received is what its
/// syncs delivered and, for an event no sync carried, the room's history paged back to its beginning; a wait finds a
/// message only the history holds and says so; no rows file keeps a peer class or starts a peer host of its own. The
/// module runs in the system's Python, isolated and without writing bytecode, and must run exactly its number of checks,
/// so a check that stopped being discovered fails too.
@Suite(.scratchDirectory)
struct AcceptanceOtherClientTests {
    /// The number of checks `test_nio_peers.py` holds.
    static let checks = 8

    /// Every check passes, and the module ran as many checks as it holds.
    @Test func otherClientChecksPassEveryCheck() async throws {
        // Arrange
        let folder = Tooling.repositoryRoot.appending(path: "scripts/acceptance", directoryHint: .isDirectory).path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"), arguments: ["-I", "-B", "-m", "unittest", "discover", "-s", folder, "-t", folder, "-p", "test_nio_peers.py"])

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(result.standardError.contains("\nRan \(Self.checks) tests in "), "\(result.standardError)")
    }
}
