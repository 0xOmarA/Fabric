import FabricTestScratchTesting
import Foundation
import Testing

/// Lint L48 (hostile-input audit A10): an integer decoded from JSON in a wire model (FabricProtocol, FabricAPI), or
/// under a member name the wire uses anywhere else in Sources/ (snake_case, `age`, `ts`), goes through `WireNumber` or
/// `HintField.readCount` on the same line; the app's own camelCase payloads, test-support targets, comments and
/// allowlisted functions are not findings.
@Suite(.scratchDirectory)
struct LintWireNumberRuleTests {
    /// The fixture roots of L48, by name.
    static let fixtures: [BoundaryFixture] = {
        let folder = Tooling.lintFixtures.appending(path: "L48", directoryHint: .isDirectory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted().map {
            BoundaryFixture(rule: "L48", name: $0, directory: folder.appending(path: $0, directoryHint: .isDirectory))
        }
    }()

    /// Each unbounded decode is found at its line with its member as the symbol; the bounded and exempt shapes are not.
    @Test(arguments: Self.fixtures)
    func integersFromTheWireAreBoundedWhereTheyAreDecoded(fixture: BoundaryFixture) async throws {
        // Arrange
        let root = try Tooling.copyToScratch(fixture.directory)
        let expected = try fixture.expectedFindings()

        // Act
        let result = try await Tooling.run(Tooling.script("lint.sh"), arguments: ["--root", root.path(percentEncoded: false), "--rules", "L48"])

        // Assert
        #expect(result.standardOutput == expected)
        #expect(result.status == (expected.isEmpty ? 0 : 1))
    }

    /// Both fixtures are present; a folder that went missing would silently drop a case.
    @Test func everyWireNumberCaseHasItsFixture() {
        // Arrange
        let names = Set(Self.fixtures.map(\.testDescription))

        // Act
        let missing = ["L48/bad", "L48/good"].filter { !names.contains($0) }

        // Assert
        #expect(missing.isEmpty)
    }
}
