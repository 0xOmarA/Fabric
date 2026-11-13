import FabricTestScratchTesting
import Foundation
import Testing

/// A row's real clicks (`scripts/acceptance/test_kit_clicks.py`): what `App.click`, `App.right_click`, `App.drag` and
/// `App.press(real_click: true)` ask the outside driver to post, that the in-app driver skips the row instead of posting,
/// that wrong arguments post nothing, and that a click meeting no window waits for the next one. What a posted click
/// reaches is proved by scripts/acceptance/click_probe.py. The module runs in the system's Python, isolated and without
/// writing bytecode, and must run exactly its number of checks, so a check that stopped being discovered fails too.
@Suite(.scratchDirectory)
struct AcceptanceRealClickTests {
    /// The number of checks `test_kit_clicks.py` holds.
    static let checks = 6

    /// Every check passes, and the module ran as many checks as it holds.
    @Test func realClickChecksPassEveryCheck() async throws {
        // Arrange
        let folder = Tooling.repositoryRoot.appending(path: "scripts/acceptance", directoryHint: .isDirectory).path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"), arguments: ["-I", "-B", "-m", "unittest", "discover", "-s", folder, "-t", folder, "-p", "test_kit_clicks.py"])

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(result.standardError.contains("\nRan \(Self.checks) tests in "), "\(result.standardError)")
    }
}
