import FabricTestScratchTesting
import Foundation
import Testing

/// Lint L50: a Swift file under a test folder that `scripts/moved-test-folders.txt` lists as moved is a finding that
/// names where the file belongs (a branch that adds one there after a split would compile it in the wrong target, or in
/// none); without the list the rule finds nothing.
@Suite(.scratchDirectory)
struct LintMovedFolderRuleTests {
    /// The fixture roots of L50, by name.
    static let fixtures: [BoundaryFixture] = {
        let folder = Tooling.lintFixtures.appending(path: "L50", directoryHint: .isDirectory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted().map {
            BoundaryFixture(rule: "L50", name: $0, directory: folder.appending(path: $0, directoryHint: .isDirectory))
        }
    }()

    /// The file added in a moved folder's old place is found with its new place; the moved and the staying files are
    /// not, and without the list nothing is.
    @Test(arguments: Self.fixtures)
    func aFileInAMovedFolderIsFoundWithWhereItBelongs(fixture: BoundaryFixture) async throws {
        // Arrange
        let root = try Tooling.copyToScratch(fixture.directory)
        let expected = try fixture.expectedFindings()

        // Act
        let result = try await Tooling.run(Tooling.script("lint.sh"), arguments: ["--root", root.path(percentEncoded: false), "--rules", "L50"])

        // Assert
        #expect(result.standardOutput == expected)
        #expect(result.status == (expected.isEmpty ? 0 : 1))
    }

    /// The three fixtures are present; a folder that went missing would silently drop a case.
    @Test func everyMovedFolderCaseHasItsFixture() {
        // Arrange
        let names = Set(Self.fixtures.map(\.testDescription))

        // Act
        let missing = ["L50/bad", "L50/good", "L50/good-no-list"].filter { !names.contains($0) }

        // Assert
        #expect(missing.isEmpty)
    }
}
