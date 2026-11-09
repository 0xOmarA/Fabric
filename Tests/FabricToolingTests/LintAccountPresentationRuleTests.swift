import FabricTestScratchTesting
import Foundation
import Testing

/// Lint L40 (account presentations; DESIGN.md 3.19): in the app role and FabricUI, every call that puts a window on
/// screen, runs a sheet or a modal session, shows a popover or asks a question of the window's prompts is a finding
/// named by its function, unless `scripts/allow/L40.txt` lists that function with a tag; each pattern has its fixture
/// with its exact findings, and an entry without a tag is itself a finding.
@Suite(.scratchDirectory)
struct LintAccountPresentationRuleTests {
    /// The fixture roots of L40, by name.
    static let fixtures: [BoundaryFixture] = {
        let folder = Tooling.lintFixtures.appending(path: "L40", directoryHint: .isDirectory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted().map {
            BoundaryFixture(rule: "L40", name: $0, directory: folder.appending(path: $0, directoryHint: .isDirectory))
        }
    }()

    /// Each fixture prints exactly its expected findings and fails only when it expects some: a window shown, a sheet
    /// begun, a popover shown, a question asked and a SwiftUI sheet, alert or dialog presented outside a scope each name
    /// their call and function; calls on the scope, names that only contain a call, comments and strings, an override's
    /// declaration, an enum case named like a SwiftUI modifier and other targets do not.
    @Test(arguments: Self.fixtures)
    func lintPrintsExactlyTheFindingsOfEachPresentationFixture(fixture: BoundaryFixture) async throws {
        // Arrange
        let root = try Tooling.copyToScratch(fixture.directory)
        let expected = try fixture.expectedFindings()

        // Act
        let result = try await Tooling.run(Tooling.script("lint.sh"), arguments: ["--root", root.path(percentEncoded: false), "--rules", "L40"])

        // Assert
        #expect(result.standardOutput == expected)
        #expect(result.status == (expected.isEmpty ? 0 : 1))
    }

    /// The fixture set covers every pattern and the tag check; a folder that went missing would silently drop a case.
    @Test func everyPresentationPatternHasItsFixture() {
        // Arrange
        let names = Set(Self.fixtures.map(\.testDescription))

        // Act
        let missing = ["L40/bad-window", "L40/bad-sheet", "L40/bad-popover", "L40/bad-prompt", "L40/bad-swiftui", "L40/bad-untagged-entry", "L40/good"]
            .filter { !names.contains($0) }

        // Assert
        #expect(missing.isEmpty)
    }
}
