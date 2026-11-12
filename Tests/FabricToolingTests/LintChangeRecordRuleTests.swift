import FabricTestScratchTesting
import Foundation
import Testing

/// Lint L46 (change records, BB 10.6): a change record whose id an earlier record of docs/architecture/00-backbone.md
/// already has is a finding, wherever the two rows sit (10.6's table or the one after the appendix's). The land merges
/// the backbone by union and a branch's merge of develop keeps both sides' new rows, so two branches that took the same
/// next id would otherwise both land it (CR-W13-173 on 2026-11-11). Each case has its fixture with its exact findings.
@Suite(.scratchDirectory)
struct LintChangeRecordRuleTests {
    /// The fixture roots of L46, by name.
    static let fixtures: [BoundaryFixture] = {
        let folder = Tooling.lintFixtures.appending(path: "L46", directoryHint: .isDirectory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted().map {
            BoundaryFixture(rule: "L46", name: $0, directory: folder.appending(path: $0, directoryHint: .isDirectory))
        }
    }()

    /// A record that repeats an earlier id is found at its own line and names the first record's line, in 10.6's table
    /// and in the table after the appendix's alike, padded cells included, once per repeat. Not found: ids that begin
    /// another (`CR-W13-17`, `CR-W13-173`), one number in two waves, citations in another cell, in prose or in another
    /// table, and a backticked first cell.
    @Test(arguments: Self.fixtures)
    func changeRecordIdsAreNeverRepeated(fixture: BoundaryFixture) async throws {
        // Arrange
        let root = try Tooling.copyToScratch(fixture.directory)
        let expected = try fixture.expectedFindings()

        // Act
        let result = try await Tooling.run(Tooling.script("lint.sh"), arguments: ["--root", root.path(percentEncoded: false), "--rules", "L46"])

        // Assert
        #expect(result.standardOutput == expected)
        #expect(result.status == (expected.isEmpty ? 0 : 1))
    }

    /// The fixture set holds the repeated id and the conforming forms; a folder that went missing would silently drop a
    /// case.
    @Test func everyChangeRecordCaseHasItsFixture() {
        // Arrange
        let names = Set(Self.fixtures.map(\.testDescription))

        // Act
        let missing = ["L46/bad-repeated-id", "L46/good"].filter { !names.contains($0) }

        // Assert
        #expect(missing.isEmpty)
    }
}
