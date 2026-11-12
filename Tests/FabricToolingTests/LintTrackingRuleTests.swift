import FabricTestScratchTesting
import Foundation
import Testing

/// One fixture root of lint L23 with the exact findings it must produce.
struct TrackingFixture: Sendable, CustomTestStringConvertible {
    /// The fixture folder name, for example `bad-continuation`.
    let name: String
    /// The fixture root.
    let directory: URL

    /// The name shown in the test report.
    var testDescription: String { "L23/\(name)" }

    /// The exact standard output lint must print on the fixture: the root's `expected-findings.txt`.
    func expectedFindings() throws -> String {
        try String(contentsOf: directory.appending(path: "expected-findings.txt"), encoding: .utf8)
    }

    /// Every fixture root of L23, in name order; an unreadable folder yields none, which the count test catches.
    static let all: [TrackingFixture] = {
        let folder = Tooling.lintFixtures.appending(path: "L23", directoryHint: .isDirectory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted().map {
            TrackingFixture(name: $0, directory: folder.appending(path: $0, directoryHint: .isDirectory))
        }
    }()
}

/// Lint L23 (untracked concurrency, BB 1.7 and 3.7): each forbidden pattern on its own fixture with its exact
/// findings and debt symbols, and the debt's owning packages.
@Suite(.scratchDirectory)
struct LintTrackingRuleTests {
    /// The packages that may own L23 debt (the rule's OWNERS).
    static let owners: Set<String> = [
        "C-NET", "C-SYNC", "C-RT-A", "C-RT-B", "C-WORK-STORE", "C-ACCOUNT-E2EE", "C-MEDIA-VOIP-NOTIFY", "C-UI", "C-APP",
        "C-AGENT", "H-CLOCK",
    ]

    /// Each fixture prints exactly its expected findings, each with the kind and number of its debt symbol, and
    /// fails only when it expects some.
    @Test(arguments: TrackingFixture.all)
    func lintPrintsExactlyTheFindingsOfEachTrackingFixture(fixture: TrackingFixture) async throws {
        // Arrange
        let root = try Tooling.copyToScratch(fixture.directory)
        let expected = try fixture.expectedFindings()

        // Act
        let result = try await Tooling.run(Tooling.script("lint.sh"), arguments: ["--root", root.path(), "--rules", "L23"])

        // Assert
        #expect(result.standardOutput == expected)
        #expect(result.status == (expected.isEmpty ? 0 : 1))
    }

    /// The fixture set covers every pattern of the rule; a folder that went missing would silently drop a case.
    @Test func everyTrackingPatternHasItsFixture() {
        // Arrange
        let names = Set(TrackingFixture.all.map(\.name))

        // Act
        let missing = [
            "bad-task-group", "bad-discarding-task-group", "bad-async-let", "bad-continuation", "bad-async-stream",
            "bad-for-await-stream", "bad-dispatch-source", "bad-async-after", "bad-url-session",
            "bad-notification-center", "bad-workspace", "bad-callback-after-external-wait", "bad-debt-without-owner",
            "bad-debt-unknown-owner", "bad-debt-grown-in-file", "bad-debt-paid", "good", "good-debt-and-allowlist",
        ].filter { !names.contains($0) }

        // Assert
        #expect(missing.isEmpty)
    }

    /// Every entry of the repository's debt lists (`scripts/debt/L<n>.txt`) names exactly one owning package, first in
    /// its reason, out of the owners its rule declares (`@OWNERS` in `scripts/lint/rules/L<n>.pm`; L23's are `owners`),
    /// so every entry has one owner. L23's own list is empty once its clock packages converted
    /// every site, so the check reads every list, and the lists read must hold entries: a wrong path or a parse that
    /// finds nothing cannot pass.
    @Test func everyRepositoryDebtEntryNamesOneOwningPackage() throws {
        // Arrange
        let folder = Tooling.repositoryRoot.appending(path: "scripts/debt", directoryHint: .isDirectory)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
            .filter { $0.hasSuffix(".txt") }.sorted()
        let lists = try names.map { try RepositoryDebtList(rule: String($0.dropLast(".txt".count)), root: Tooling.repositoryRoot) }

        // Act
        let unowned = lists.flatMap(\.unownedEntries)
        let entries = lists.map(\.entries.count).reduce(0, +)

        // Assert
        #expect(names.contains("L23.txt"))
        #expect(lists.first { $0.rule == "L23" }?.owners == Self.owners)
        #expect(lists.allSatisfy { !$0.owners.isEmpty })
        #expect(entries > 0)
        #expect(unowned.isEmpty)
    }
}

/// One debt list of the repository with the owners its rule declares.
private struct RepositoryDebtList {
    /// The rule, for example `L23`.
    let rule: String
    /// The packages the rule's `@OWNERS` names.
    let owners: Set<String>
    /// The list's entries, comments and blank lines left out.
    let entries: [String]

    /// Reads `scripts/debt/<rule>.txt` and the `@OWNERS` of `scripts/lint/rules/<rule>.pm` under `root`.
    init(rule: String, root: URL) throws {
        self.rule = rule
        let module = try String(contentsOf: root.appending(path: "scripts/lint/rules/\(rule).pm"), encoding: .utf8)
        let declared = module.firstMatch(of: /(?:our|my) @OWNERS = qw\(([^)]*)\)/).map { String($0.output.1) } ?? ""
        owners = Set(declared.split(whereSeparator: \.isWhitespace).map(String.init))
        let text = try String(contentsOf: root.appending(path: "scripts/debt/\(rule).txt"), encoding: .utf8)
        entries = text.split(separator: "\n").map(String.init).filter { !$0.hasPrefix("#") && !$0.isEmpty }
    }

    /// The entries whose reason does not start with one of `owners` and a colon, or names another of them too.
    var unownedEntries: [String] {
        entries.filter { entry in
            let reason = entry.components(separatedBy: "  # ").dropFirst().joined(separator: "  # ")
            let first = reason.split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
            let named = owners.filter { owner in
                reason.range(of: "(^|[^A-Z0-9-])\(owner)($|[^A-Z0-9-])", options: .regularExpression) != nil
            }
            return !owners.contains(first) || named != [first]
        }
    }
}
