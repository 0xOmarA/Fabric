import FabricTestScratchTesting
import Foundation
import Testing

/// Lint L47 (requirement 8, "Logging"; BB 7.2): a `.public` log interpolation in Sources/ never builds its text by
/// printing a value: `String(describing:)`, `String(reflecting:)`, a `description`, `debugDescription` or
/// `localizedDescription`, a string literal or `dump(` inside it is a finding, one per interpolation; `\(cases:)`, a
/// named property, a private or hashed value and comments are not. The compiler refuses the rest (`PublicLogValue`).
@Suite(.scratchDirectory)
struct LintPublicLogRuleTests {
    /// The fixture roots of L47, by name.
    static let fixtures: [BoundaryFixture] = {
        let folder = Tooling.lintFixtures.appending(path: "L47", directoryHint: .isDirectory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted().map {
            BoundaryFixture(rule: "L47", name: $0, directory: folder.appending(path: $0, directoryHint: .isDirectory))
        }
    }()

    /// Each way of printing a value inside a public interpolation is found at its line, a second interpolation of a line
    /// too; the shapes that stay are not.
    @Test(arguments: Self.fixtures)
    func publicLogInterpolationsNeverPrintAValue(fixture: BoundaryFixture) async throws {
        // Arrange
        let root = try Tooling.copyToScratch(fixture.directory)
        let expected = try fixture.expectedFindings()

        // Act
        let result = try await Tooling.run(Tooling.script("lint.sh"), arguments: ["--root", root.path(percentEncoded: false), "--rules", "L47"])

        // Assert
        #expect(result.standardOutput == expected)
        #expect(result.status == (expected.isEmpty ? 0 : 1))
    }

    /// Both fixtures are present; a folder that went missing would silently drop a case.
    @Test func everyPublicLogCaseHasItsFixture() {
        // Arrange
        let names = Set(Self.fixtures.map(\.testDescription))

        // Act
        let missing = ["L47/bad", "L47/good"].filter { !names.contains($0) }

        // Assert
        #expect(missing.isEmpty)
    }
}
