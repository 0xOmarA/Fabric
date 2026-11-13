import FabricTestScratchTesting
import Foundation
import Testing

/// The acceptance runner's outside check of who owns an account store (`scripts/acceptance/test_kit_store_ownership.py`,
/// over `kit.store_ownership`, which `Row.store_writers` and rows L3 and F6 read): with real processes holding the files,
/// the holder of `owner.lock` with a writer connection owns; a read-write descriptor SQLite parked for a closed writer
/// connection and a process waiting for the lock are evidence, not owners; writer connections in two processes, or one
/// outside the lock, fail. The module must run exactly its number of checks, so a check that stopped being discovered
/// fails.
@Suite(.scratchDirectory)
struct AcceptanceStoreOwnershipCheckTests {
    /// Every check of the module passes, and it ran as many checks as it holds.
    @Test func everyStoreOwnershipCheckHolds() async throws {
        // Arrange
        let folder = Tooling.repositoryRoot.appending(path: "scripts/acceptance", directoryHint: .isDirectory).path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"), arguments: ["-I", "-B", "-m", "unittest", "discover", "-s", folder, "-p", "test_kit_store_ownership.py"])

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(result.standardError.contains("\nRan 5 tests in "), "\(result.standardError)")
    }
}
