import FabricTestScratchTesting
import Foundation
import Testing

/// The nio peer's Python unit checks (`Tests/Peers/nio/test_*.py`): a failure the peer did not raise on purpose names the
/// line that raised it, so a bare `assert` inside nio reaches a test as its source line and not as
/// `CounterpartFailure(kind: .unknown("AssertionError"), message: "")`; and no SAS verification of a peer ends by the
/// wall clock, which a busy Mac outran in a whole check on 23 November. Each module runs in the shared venv's Python,
/// isolated and without writing bytecode into the repository, and must run exactly its number of checks, so a module
/// whose checks stopped being discovered fails too.
@Suite(.scratchDirectory)
struct NioPeerUnitCheckTests {
    /// The checks' folder, beside the peer they import.
    private static let peerFolder = Tooling.repositoryRoot.appending(path: "Tests/Peers/nio", directoryHint: .isDirectory)

    /// Each module passes every check.
    @Test(arguments: NioPeerCheckModule.allCases)
    func nioPeerCheckModulePassesEveryCheck(module: NioPeerCheckModule) async throws {
        // Arrange
        let python = Tooling.repositoryRoot.appending(path: ".tools/venv/bin/python")
        let folder = Self.peerFolder.path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            python, arguments: ["-I", "-B", "-m", "unittest", "discover", "-s", folder, "-t", folder, "-p", "\(module.rawValue).py"])

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(result.standardError.contains("\nRan \(module.checks) tests in "), "\(result.standardError)")
    }
}

/// A module of the nio peer's checks.
enum NioPeerCheckModule: String, CaseIterable, Sendable {
    /// `describe_failure`.
    case failureDescription = "test_failure_description"
    /// nio's SAS lifetimes lifted.
    case noWallClockEnd = "test_no_wall_clock_end"

    /// How many checks the module holds.
    var checks: Int {
        switch self {
        case .failureDescription: 3
        case .noWallClockEnd: 2
        }
    }
}
