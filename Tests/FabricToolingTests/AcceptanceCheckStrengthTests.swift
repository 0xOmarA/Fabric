import FabricTestScratchTesting
import Foundation
import Testing

/// The real-app rows' checks that used to pass without having looked (`scripts/acceptance/test_check_strength.py`): a
/// read of the window the driver could not make, a message only in the sidebar's preview, a transcript not loaded or of
/// another conversation, a warning row outside the transcript, a unified log read that returned nothing or no marker, a
/// connection watcher or owner sampler that stopped, a TURN request signed with another password, a server history that
/// did not reach the room's beginning, and a notification list that was never read. Each must fail the row. The module
/// runs in the system's Python, isolated and without writing bytecode, and must run exactly its number of checks, so a
/// check that stopped being discovered fails too.
@Suite(.scratchDirectory)
struct AcceptanceCheckStrengthTests {
    /// The number of unittest test methods in `scripts/acceptance/test_check_strength.py`.
    static let checks = 64

    /// Every check passes, and the module ran as many checks as it holds.
    @Test func checkStrengthChecksPassEveryCheck() async throws {
        // Arrange
        let folder = Tooling.repositoryRoot.appending(path: "scripts/acceptance", directoryHint: .isDirectory).path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"), arguments: ["-I", "-B", "-m", "unittest", "discover", "-s", folder, "-t", folder, "-p", "test_check_strength.py"])

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(result.standardError.contains("\nRan \(Self.checks) tests in "), "\(result.standardError)")
    }
}
