import FabricTestScratchTesting
import Foundation
import Testing

/// Lint L42 (capability subjects; PLAN W15.2): in the capability tests and the harness's capability folder, building a
/// type that a production target declares is a finding named by the type, and so is a closure assigned to a property
/// (a seam of what the composition built, replaced), named by the property, unless `scripts/allow/L42.txt` lists it with
/// a tag; each case has its fixture with its exact findings.
@Suite(.scratchDirectory)
struct LintCapabilitySubjectRuleTests {
    /// The fixture roots of L42, by name.
    static let fixtures: [BoundaryFixture] = {
        let folder = Tooling.lintFixtures.appending(path: "L42", directoryHint: .isDirectory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted().map {
            BoundaryFixture(rule: "L42", name: $0, directory: folder.appending(path: $0, directoryHint: .isDirectory))
        }
    }()

    /// A capability test that builds its subject is found: an initialiser call, a static factory, `.init(`, a generic
    /// type's initialiser and a production type the test did not declare itself, each named by its type and line, and
    /// the harness's capability folder too. The root the allowlist lists, the test's own double named like a production
    /// type, harness types, comments, strings and other test targets are not; an allowlist entry without a tag is.
    @Test(arguments: Self.fixtures)
    func capabilityTestsNeverConstructTheirSubject(fixture: BoundaryFixture) async throws {
        // Arrange
        let root = try Tooling.copyToScratch(fixture.directory)
        let expected = try fixture.expectedFindings()

        // Act
        let result = try await Tooling.run(Tooling.script("lint.sh"), arguments: ["--root", root.path(percentEncoded: false), "--rules", "L42"])

        // Assert
        #expect(result.standardOutput == expected)
        #expect(result.status == (expected.isEmpty ? 0 : 1))
    }

    /// The fixture set covers the constructions and the tag check; a folder that went missing would silently drop a case.
    @Test func everyCapabilitySubjectCaseHasItsFixture() {
        // Arrange
        let names = Set(Self.fixtures.map(\.testDescription))

        // Act
        let missing = ["L42/bad-replaced-seam", "L42/bad-subject", "L42/bad-untagged-entry", "L42/good"].filter { !names.contains($0) }

        // Assert
        #expect(missing.isEmpty)
    }
}
