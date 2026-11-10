import FabricTestScratchTesting
import Foundation
import Testing

/// The test driver's two permission request options (Screen Recording's and Accessibility's, `all`) raise a system
/// prompt, so only the owner's one-time setup command starts them (DESIGN.md 4.4; docs/TESTING.md section 2 "Devices",
/// product owner 2026-11-09): no script, test or tool of the repository passes either option. The driver that parses
/// them, its own tests and prose (docs/, Markdown, text lists such as allowlist reasons) are the only files that name
/// them. Nothing under docs/ runs (its JSON files are review records), so docs/ is prose whatever the extension, and a
/// docs change never needs this test. The scripts, the driver and its tests, and the platform checks that start it
/// select this test when they change (scripts/test-runtime-edges.txt).
@Suite(.scratchDirectory)
struct PermissionRequestOptionTests {
    /// Every file of the work tree that names an option is the driver, its tests or prose.
    @Test func onlyTheDriverItsTestsAndProseNameAPermissionRequestOption() async throws {
        // Arrange
        let root = Tooling.repositoryRoot
        let files = try await AffectedRepository.trackedFiles()

        // Act
        let naming = files.filter { path in
            guard let text = try? String(contentsOf: root.appending(path: path), encoding: .utf8) else {
                return false
            }
            return PermissionRequestOption.all.contains { text.contains($0) }
        }

        // Assert
        #expect(naming.filter { !PermissionRequestOption.mayName($0) } == [])
        #expect(naming.contains("Sources/FabricTestDriver/Launch/DriverProcess.swift"))
    }
}

/// The options and the files that may name them.
enum PermissionRequestOption {
    /// The driver's two options that ask macOS for a grant.
    static let all = ["--request-" + "screen-recording", "--request-" + "accessibility"]

    /// The folders whose files may name an option: the driver, which parses them, and its own tests.
    static let folders = ["Sources/FabricTestDriver/", "Tests/FabricTestDriverTests/"]

    /// Whether `path` may name an option: a file of `folders`, or prose (anything under docs/, Markdown, a text
    /// list's reasons).
    static func mayName(_ path: String) -> Bool {
        folders.contains { path.hasPrefix($0) } || path.hasPrefix("docs/") || path.hasSuffix(".md") || path.hasSuffix(".txt")
    }
}
