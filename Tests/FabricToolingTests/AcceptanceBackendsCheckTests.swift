import FabricTestScratchTesting
import Foundation
import Testing

/// The acceptance driver's backends (`scripts/acceptance/backends.py`, checked by `test_backends.py`): `auto` takes
/// the outside backend on a lit screen and the in-app one while the screen is locked, the backend line says why it
/// was chosen, only an outside run says it can be the record, a row that measures the app makes no in-app request, a
/// tree read that outlasts the driver's bound is a failed read that a wait reads again, and the comparison of the two backends names every element one side lacks once, with what lies below it, compares the
/// fields of the elements both have, skips a tree that changed while it was walked and counts a difference once per
/// walk. The module runs in the system's Python, isolated and without writing bytecode, and must run exactly its number
/// of checks, so a check that stopped being discovered fails too.
@Suite(.scratchDirectory)
struct AcceptanceBackendsCheckTests {
    /// The number of checks `test_backends.py` holds.
    static let checks = 15

    /// Every check passes, and the module ran as many checks as it holds.
    @Test func backendChecksPassEveryCheck() async throws {
        // Arrange
        let folder = Tooling.repositoryRoot.appending(path: "scripts/acceptance", directoryHint: .isDirectory).path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"), arguments: ["-I", "-B", "-m", "unittest", "discover", "-s", folder, "-t", folder, "-p", "test_backends.py"])

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(result.standardError.contains("\nRan \(Self.checks) tests in "), "\(result.standardError)")
    }
}
