import FabricTestScratchTesting
import Foundation
import Testing

/// Lint L44 (control accessibility; DESIGN.md 3.32.8): in the app role and FabricUI, `setAccessibilityLabel`,
/// `setAccessibilityRole` and `setAccessibilityElement(false)` called on a control with a cell are findings named by
/// their function, since the cell is what VoiceOver reads; so are custom actions set with `setAccessibilityCustomActions`
/// on anything, and an override of `accessibilityCustomActions()` on a control that gives itself no cell class, since an
/// outside client asks the getter, on a control the cell's. Each case has its fixture with its exact findings.
@Suite(.scratchDirectory)
struct LintControlAccessibilityRuleTests {
    /// The fixture roots of L44, by name.
    static let fixtures: [BoundaryFixture] = {
        let folder = Tooling.lintFixtures.appending(path: "L44", directoryHint: .isDirectory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted().map {
            BoundaryFixture(rule: "L44", name: $0, directory: folder.appending(path: $0, directoryHint: .isDirectory))
        }
    }()

    /// Each fixture prints exactly its expected findings and fails only when it expects some: a role and a label set on
    /// a control subclass's self (the pop-up of accessibility-01), a hiding on a subclass of that subclass, a role on a
    /// button and a label on a property or local built as a control, a label on a text field a factory of another file
    /// returns, a role on a parameter typed as a control, in both scanned targets; the helpers, a cell's own setters,
    /// views, tables, chains, `$0`, comments, strings and other targets are not; an allowlist entry without a tag is.
    /// Custom actions set on a row view and on a table, and the getter overridden on a button and on its subclass with no
    /// cell class, are findings; the getter on a view, on a button with a cell class and on that cell are not.
    @Test(arguments: Self.fixtures)
    func lintPrintsExactlyTheFindingsOfEachControlFixture(fixture: BoundaryFixture) async throws {
        // Arrange
        let root = try Tooling.copyToScratch(fixture.directory)
        let expected = try fixture.expectedFindings()

        // Act
        let result = try await Tooling.run(Tooling.script("lint.sh"), arguments: ["--root", root.path(percentEncoded: false), "--rules", "L44"])

        // Assert
        #expect(result.standardOutput == expected)
        #expect(result.status == (expected.isEmpty ? 0 : 1))
    }

    /// The fixture set covers the controls and the tag check; a folder that went missing would silently drop a case.
    @Test func everyControlAccessibilityCaseHasItsFixture() {
        // Arrange
        let names = Set(Self.fixtures.map(\.testDescription))

        // Act
        let missing = ["L44/bad-control", "L44/bad-custom-actions", "L44/bad-untagged-entry", "L44/good"].filter { !names.contains($0) }

        // Assert
        #expect(missing.isEmpty)
    }
}
