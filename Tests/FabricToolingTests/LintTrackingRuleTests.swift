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
/// findings and debt symbols, the debt's owning packages, `--debt-owner` and the `--gate` ratchet.
@Suite(.scratchDirectory)
struct LintTrackingRuleTests {
    /// The packages that may own L23 debt (the rule's OWNERS).
    static let owners: Set<String> = [
        "C-NET", "C-SYNC", "C-RT-A", "C-RT-B", "C-WORK-STORE", "C-ACCOUNT-E2EE", "C-MEDIA-VOIP-NOTIFY", "C-UI", "C-APP",
        "C-AGENT", "H-CLOCK",
    ]

    /// A file with one raw continuation in a module C-NET owns and one plain stream in a module C-SYNC owns.
    static let twoSites: [String: String] = [
        "Sources/FabricNet/Waiter.swift":
            "/// Waits.\nfunc wait(_ r: (CheckedContinuation<Void, Never>) -> Void) async {\n    await withCheckedContinuation { r($0) }\n}\n",
        "Sources/FabricSync/Feed.swift": "/// A feed.\nlet feed = AsyncStream<Int>.makeStream()\n",
    ]

    /// The debt of `twoSites`, one entry per package.
    static let twoSitesDebt = """
        Sources/FabricNet/Waiter.swift:continuation#1  # C-NET: raw continuation
        Sources/FabricSync/Feed.swift:async-stream#1  # C-SYNC: plain AsyncStream

        """

    /// A root holding `files`.
    static func root(_ files: [String: String]) throws -> LintRoot {
        let root = try LintRoot.make()
        for (path, text) in files { try root.write(path, text) }
        return root
    }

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
    /// so `--debt-owner` finds each package's whole share. L23's own list is empty once its clock packages converted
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

    /// L25's debt (process kills and process-wide crash arming) is paid: the packages that held it (S-PORT-PN,
    /// S-PORT-REST, I-GUEST) ported or deleted the tests it named and left the owners, so no entry is left and the
    /// owners are only the packages still unfinished. Debt only shrinks (`scripts/lint.sh --gate`), so a returning
    /// entry, or a landed package kept as an owner that would point `--debt-owner` at a finished one, fails here.
    @Test func killDebtIsPaidAndOwnedOnlyByUnfinishedPorts() throws {
        // Arrange
        let expected: Set<String> = ["I-SYNC-ENGINE", "P-LATENCY-UI", "S-REAL-PROCESS"]

        // Act
        let list = try RepositoryDebtList(rule: "L25", root: Tooling.repositoryRoot)

        // Assert
        #expect(list.owners == expected)
        #expect(list.entries.isEmpty)
        #expect(list.unownedEntries.isEmpty)
    }

    /// `--debt-owner` lists only the named package's entries, with their location, and fails while any remain.
    @Test func debtOwnerListsOnlyThePackagesEntries() async throws {
        // Arrange
        let root = try Self.root(Self.twoSites.merging(["scripts/debt/L23.txt": Self.twoSitesDebt]) { _, new in new })

        // Act
        let result = try await root.lint(["--rules", "L23", "--debt-owner", "C-SYNC"])

        // Assert
        #expect(
            result.standardOutput
                == "L23 scripts/debt/L23.txt:2: Sources/FabricSync/Feed.swift:async-stream#1  # C-SYNC: plain AsyncStream\n")
        #expect(result.standardError.contains("lint: C-SYNC owns 1 debt entry"))
        #expect(result.status == 1)
    }

    /// A package that owns no entry is done: nothing listed, exit 0.
    @Test func debtOwnerOfAPackageWithoutEntriesIsClean() async throws {
        // Arrange
        let root = try Self.root(Self.twoSites.merging(["scripts/debt/L23.txt": Self.twoSitesDebt]) { _, new in new })

        // Act
        let result = try await root.lint(["--rules", "L23", "--debt-owner", "H-CLOCK"])

        // Assert
        #expect(result.standardOutput.isEmpty)
        #expect(result.standardError.contains("lint: H-CLOCK owns 0 debt entries"))
        #expect(result.status == 0)
    }

    /// A misspelt package is a usage error, never an empty (finished) list.
    @Test func debtOwnerRefusesAPackageNoRuleKnows() async throws {
        // Arrange
        let root = try Self.root(Self.twoSites.merging(["scripts/debt/L23.txt": Self.twoSitesDebt]) { _, new in new })

        // Act
        let result = try await root.lint(["--rules", "L23", "--debt-owner", "C-NTE"])

        // Assert
        #expect(result.standardOutput.isEmpty)
        #expect(result.standardError.contains("--debt-owner C-NTE: no selected rule has debt that package can own"))
        #expect(result.status == 64)
    }

    /// Once develop has the debt list, `--gate` refuses an entry it lacks (a new site added to the debt).
    @Test func gateRefusesL23DebtGrowth() async throws {
        // Arrange
        let root = try Self.root([
            "Sources/FabricNet/Waiter.swift": Self.twoSites["Sources/FabricNet/Waiter.swift"] ?? "",
            "scripts/debt/L23.txt": "Sources/FabricNet/Waiter.swift:continuation#1  # C-NET: raw continuation\n",
        ])
        try await root.git(["init", "-q", "-b", "develop"])
        try await root.git(["add", "-A"])
        try await root.git(["commit", "-q", "-m", "base"])
        for (path, text) in Self.twoSites { try root.write(path, text) }
        try root.write("scripts/debt/L23.txt", Self.twoSitesDebt)

        // Act
        let result = try await root.lint(["--rules", "L23", "--gate", "--base", "develop"])

        // Assert
        #expect(
            result.standardOutput
                == "L23 scripts/debt/L23.txt:2: debt entry Sources/FabricSync/Feed.swift:async-stream#1 is not on develop; debt only shrinks\n")
        #expect(result.status == 1)
    }

    /// The seed that comes with the rule passes `--gate`: develop has neither the rule's module nor its debt.
    @Test func gateAcceptsTheSeedOfARuleTheBaseLacks() async throws {
        // Arrange
        let root = try Self.root(["README": "base\n"])
        try await root.git(["init", "-q", "-b", "develop"])
        try await root.git(["add", "-A"])
        try await root.git(["commit", "-q", "-m", "base"])
        for (path, text) in Self.twoSites { try root.write(path, text) }
        try root.write("scripts/debt/L23.txt", Self.twoSitesDebt)

        // Act
        let result = try await root.lint(["--rules", "L23", "--gate", "--base", "develop"])

        // Assert
        #expect(result.standardOutput.isEmpty)
        #expect(result.status == 0)
    }

    /// Once develop has the rule, debt that develop lacks entirely is growth from zero and is refused.
    @Test func gateRefusesNewDebtOfARuleTheBaseHas() async throws {
        // Arrange
        let root = try Self.root(["scripts/lint/rules/L23.pm": "# the rule on develop\n"])
        try await root.git(["init", "-q", "-b", "develop"])
        try await root.git(["add", "-A"])
        try await root.git(["commit", "-q", "-m", "base"])
        try root.write("Sources/FabricSync/Feed.swift", Self.twoSites["Sources/FabricSync/Feed.swift"] ?? "")
        try root.write("scripts/debt/L23.txt", "Sources/FabricSync/Feed.swift:async-stream#1  # C-SYNC: plain AsyncStream\n")

        // Act
        let result = try await root.lint(["--rules", "L23", "--gate", "--base", "develop"])

        // Assert
        #expect(
            result.standardOutput
                == "L23 scripts/debt/L23.txt:1: debt entry Sources/FabricSync/Feed.swift:async-stream#1 is not on develop; debt only shrinks\n")
        #expect(result.status == 1)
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
