import FabricTestScratchTesting
import Foundation
import Testing

/// The acceptance runner's outside check of who owns an account store (`scripts/acceptance/test_kit_store_ownership.py`,
/// over `kit.store_ownership`, which `Row.store_writers` and rows L3 and F6 read): with real processes holding the files,
/// the holder of `owner.lock` with a writer connection owns; a read-write descriptor SQLite parked for a closed writer
/// connection and a process waiting for the lock are evidence, not owners; writer connections in two processes, or one
/// outside the lock, fail. Every check named here must run and pass, so a named check that stopped being discovered
/// fails the test.
@Suite(.scratchDirectory)
struct AcceptanceStoreOwnershipCheckTests {
    /// The checks that must run and pass, by name.
    static let checks = [
        "test_a_parked_descriptor_and_a_waiter_are_evidence_not_owners",
        "test_a_writer_connection_outside_the_lock_fails",
        "test_no_process_no_owner",
        "test_the_lock_holder_with_a_writer_connection_owns",
        "test_writer_connections_in_two_lock_holders_fail",
    ]

    /// Every named check of the module runs and passes, and the module passes as a whole.
    @Test func everyStoreOwnershipCheckHolds() async throws {
        // Arrange
        let folder = Tooling.repositoryRoot.appending(path: "scripts/acceptance", directoryHint: .isDirectory).path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"), arguments: ["-I", "-B", "-m", "unittest", "discover", "-v", "-s", folder, "-p", "test_kit_store_ownership.py"])

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        let passed = Set(result.standardError.split(separator: "\n").filter { $0.hasSuffix(" ... ok") }.compactMap { $0.split(separator: " ").first.map(String.init) })
        #expect(Self.checks.filter { !passed.contains($0) } == [], "\(result.standardError)")
    }
}
