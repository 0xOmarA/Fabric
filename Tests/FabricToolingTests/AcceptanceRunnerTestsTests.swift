import FabricTestScratchTesting
import Foundation
import Testing

/// The acceptance runner's whole Python set (`scripts/acceptance/test_*.py`) in one run: the kit's own checks, every
/// row's judge and proxy, rowcheck's rules, the expected-results file naming every row the runner has
/// (`test_expected.py`), and every rows file loading. Before this suite a missing line in `expected.txt`, a broken
/// kit test or a rows file that no longer loads failed only in a helper's own round, never in the lead's check (found
/// 2026-11-17). The set runs in the system's Python, isolated and without writing bytecode, about a minute on an idle
/// Mac. It must run exactly as many checks as the files declare (`def test_…` lines in the `test_*.py` files), so a
/// module that no longer imports or a check that stopped being discovered fails too, and no count needs updating when a
/// check is added.
@Suite(.scratchDirectory)
struct AcceptanceRunnerTestsTests {
    /// The checks the runner's test files declare: their `def test_` lines.
    static func declared(in folder: URL) throws -> Int {
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("test_") && $0.pathExtension == "py" }
        var count = 0
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            count += text.split(separator: "\n").filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("def test_") }.count
        }
        return count
    }

    /// Every check of the runner's Python set passes, and the run ran every check the files declare.
    @Test func everyRunnerCheckRunsAndPasses() async throws {
        // Arrange
        let folderURL = Tooling.repositoryRoot.appending(path: "scripts/acceptance", directoryHint: .isDirectory)
        let folder = folderURL.path(percentEncoded: false)
        let declared = try Self.declared(in: folderURL)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"), arguments: ["-I", "-B", "-m", "unittest", "discover", "-s", folder, "-t", folder, "-p", "test_*.py"])

        // Assert
        let failures = result.standardError.split(separator: "\n").filter { $0.hasPrefix("ERROR: ") || $0.hasPrefix("FAIL: ") }
        #expect(result.status == 0, "\(failures.prefix(20).joined(separator: "\n"))\n\(result.standardError.suffix(2_000))")
        #expect(declared > 300, "the runner's test files declare \(declared) checks")
        #expect(result.standardError.contains("\nRan \(declared) tests in "), "\(result.standardError.suffix(600))")
    }
}
