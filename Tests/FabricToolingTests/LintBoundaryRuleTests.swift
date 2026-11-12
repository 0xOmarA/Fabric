import FabricTestScratchTesting
import Foundation
import Testing

/// One fixture root of the boundary rules L24 to L27 and L41 with the exact findings it must produce.
struct BoundaryFixture: Sendable, CustomTestStringConvertible {
    /// The rule, `L24` to `L27`, `L41`, `L45` or `L46`.
    let rule: String
    /// The fixture folder name, for example `bad-system-host-kill`.
    let name: String
    /// The fixture root.
    let directory: URL

    /// The name shown in the test report.
    var testDescription: String { "\(rule)/\(name)" }

    /// The exact standard output lint must print on the fixture: the root's `expected-findings.txt`.
    func expectedFindings() throws -> String {
        try String(contentsOf: directory.appending(path: "expected-findings.txt"), encoding: .utf8)
    }

    /// The boundary rules.
    static let rules = ["L24", "L25", "L26", "L27", "L41"]

    /// Every fixture root of the boundary rules, by rule and then name; an unreadable folder yields none, which the
    /// completeness test catches.
    static let all: [BoundaryFixture] = rules.flatMap { rule -> [BoundaryFixture] in
        let folder = Tooling.lintFixtures.appending(path: rule, directoryHint: .isDirectory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted().map {
            BoundaryFixture(rule: rule, name: $0, directory: folder.appending(path: $0, directoryHint: .isDirectory))
        }
    }
}

/// Lint L24 to L27 and L41 (BB 1.7; docs/TESTING.md sections 2 and 3): spawns and servers, crash arming and process
/// kills, window-server calls, test-only APIs in production and real devices in tests, each pattern on its own fixture
/// with its exact findings, the tags their allowlist entries carry and L25's count of one real kill per store kind.
@Suite(.scratchDirectory)
struct LintBoundaryRuleTests {
    /// Each fixture prints exactly its expected findings and fails only when it expects some.
    @Test(arguments: BoundaryFixture.all)
    func lintPrintsExactlyTheFindingsOfEachBoundaryFixture(fixture: BoundaryFixture) async throws {
        // Arrange
        let root = try Tooling.copyToScratch(fixture.directory)
        let expected = try fixture.expectedFindings()

        // Act
        let result = try await Tooling.run(
            Tooling.script("lint.sh"), arguments: ["--root", root.path(percentEncoded: false), "--rules", fixture.rule])

        // Assert
        #expect(result.standardOutput == expected)
        #expect(result.status == (expected.isEmpty ? 0 : 1))
    }

    /// The fixture set covers every pattern and list check of the five rules; a folder that went missing would
    /// silently drop a case.
    @Test func everyBoundaryPatternHasItsFixture() {
        // Arrange
        let names = Set(BoundaryFixture.all.map(\.testDescription))

        // Act
        let missing = [
            "L24/bad-process", "L24/bad-test-support-target", "L24/bad-exit-test", "L24/bad-own-server",
            "L24/bad-real-long-poll", "L24/bad-open-application", "L24/bad-max-servers", "L24/bad-untagged-entry",
            "L24/bad-debt-unknown-owner", "L24/good",
            "L25/bad-crash-points-arm", "L25/bad-crash-points-parse", "L25/bad-terminate", "L25/bad-crash-at",
            "L25/bad-kill-sigkill", "L25/bad-kill-verb-parameters", "L25/bad-system-host-kill", "L25/bad-managed-process-kill",
            "L25/bad-process-terminate", "L25/bad-two-account-store-kills", "L25/bad-unknown-store-kind",
            "L25/bad-untagged-entry", "L25/good",
            "L26/bad-order-front", "L26/bad-modal", "L26/bad-app-windows", "L26/bad-activate", "L26/bad-pasteboard",
            "L26/bad-defer-false", "L26/bad-screens", "L26/bad-untagged-entry", "L26/good",
            "L27/bad-test-vfs", "L27/bad-store-templates", "L27/bad-crash-scope-actions",
            "L27/bad-test-support-import", "L27/bad-new-target", "L27/bad-untagged-entry", "L27/good",
            "L41/bad-real-engine", "L41/bad-sounds", "L41/bad-capture", "L41/bad-untagged-entry", "L41/bad-approval",
            "L41/bad-approval-undocumented", "L41/bad-prompts", "L41/bad-production-beep", "L41/good",
        ].filter { !names.contains($0) }

        // Assert
        #expect(missing.isEmpty)
    }

    /// Without the store kinds L25 cannot count the `store:` entries, so the run is an internal error, never clean.
    @Test func storeEntriesWithoutTheStoreKindsAreAnInternalError() async throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write(
            "Tests/FabricStoreTests/KillTests.swift",
            "import Darwin\n\n/// Kills.\nfunc killChild(_ pid: pid_t) {\n    kill(pid, SIGKILL)\n}\n")
        try root.write(
            "scripts/allow/L25.txt",
            "Tests/FabricStoreTests/KillTests.swift:killChild  # store:accountStore: the account store's one real kill\n")

        // Act
        let result = try await root.lint(["--rules", "L25"])

        // Assert
        #expect(result.standardOutput.isEmpty)
        #expect(
            result.standardError.contains(
                "rule L25 cannot read the cases of StoreFileKind from Sources/FabricStore/Files/StoreFileKind.swift"))
        #expect(result.status == 70)
    }

    /// One real kill of each of three store kinds is allowed: the count is per kind, not per list.
    @Test func oneRealKillOfEachStoreKindIsClean() async throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write(
            "Sources/FabricStore/Files/StoreFileKind.swift",
            "/// Kinds.\npackage enum StoreFileKind {\n    case accountStore\n    case inbox, registry\n}\n")
        try root.write(
            "Tests/FabricStoreTests/KillTests.swift",
            "import Darwin\n\n/// Kills.\nfunc killInbox(_ pid: pid_t) {\n    kill(pid, SIGKILL)\n}\n\n"
                + "/// Kills.\nfunc killRegistry(_ pid: pid_t) {\n    kill(pid, SIGKILL)\n}\n\n"
                + "/// Kills.\nfunc killAccountStore(_ pid: pid_t) {\n    kill(pid, SIGKILL)\n}\n")
        try root.write(
            "scripts/allow/L25.txt",
            "Tests/FabricStoreTests/KillTests.swift:killInbox  # store:inbox: the inbox's one real kill\n"
                + "Tests/FabricStoreTests/KillTests.swift:killRegistry  # store:registry: the registry's one real kill\n"
                + "Tests/FabricStoreTests/KillTests.swift:killAccountStore  # store:accountStore: the account store's one real kill\n")

        // Act
        let result = try await root.lint(["--rules", "L25"])

        // Assert
        #expect(result.standardOutput.isEmpty)
        #expect(result.status == 0)
    }

    /// A tag that takes no value refuses one (`harness:x:`), and `store:` refuses to go without its kind.
    @Test func tagsWithAMisplacedOrMissingValueAreUntagged() async throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write(
            "Sources/FabricStore/Files/StoreFileKind.swift", "/// Kinds.\npackage enum StoreFileKind {\n    case inbox\n}\n")
        try root.write(
            "Tests/FabricStoreTests/KillTests.swift",
            "import Darwin\n\n/// Kills.\nfunc first(_ pid: pid_t) {\n    kill(pid, SIGKILL)\n}\n\n"
                + "/// Kills.\nfunc second(_ pid: pid_t) {\n    kill(pid, SIGKILL)\n}\n")
        try root.write(
            "scripts/allow/L25.txt",
            "Tests/FabricStoreTests/KillTests.swift:first  # harness:inbox: a value where none belongs\n"
                + "Tests/FabricStoreTests/KillTests.swift:second  # store: no kind\n")

        // Act
        let result = try await root.lint(["--rules", "L25"])

        // Assert
        let tags = "harness:, opt-in:, real-process:, store:<value>:, tooling:"
        #expect(
            result.standardOutput
                == "L25 scripts/allow/L25.txt:1: allowlist entry Tests/FabricStoreTests/KillTests.swift:first carries no tag of L25; start its reason with one of \(tags) (docs/TESTING.md section 3)\n"
                + "L25 scripts/allow/L25.txt:2: allowlist entry Tests/FabricStoreTests/KillTests.swift:second carries no tag of L25; start its reason with one of \(tags) (docs/TESTING.md section 3)\n")
        #expect(result.status == 1)
    }

    /// An allowlist entry lifts the kills of its own test only: a SystemHost kill added to another test in the same
    /// file is a finding.
    @Test func killInAnotherTestOfAnAllowlistedFileIsAFinding() async throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write(
            "Tests/FabricSystemTests/Backbone/KillTests.swift",
            "/// Kills.\nfunc allowed(_ host: SystemHost) async throws {\n    try await host.kill()\n}\n\n"
                + "/// Kills.\nfunc added(_ host: SystemHost) async throws {\n    try await host.kill()\n}\n")
        try root.write(
            "scripts/allow/L25.txt",
            "Tests/FabricSystemTests/Backbone/KillTests.swift:allowed  # harness: the host's own kill self-test\n")

        // Act
        let result = try await root.lint(["--rules", "L25"])

        // Assert
        #expect(
            result.standardOutput
                == "L25 Tests/FabricSystemTests/Backbone/KillTests.swift:8: kill() in added: kills a process with SIGKILL; halt a crash world in process instead (docs/TESTING.md rule 5)\n")
        #expect(result.status == 1)
    }

    /// A `--changed` run whose only change renames a case of StoreFileKind judges the `store:` entries, which now
    /// name a kind the enum lacks, though the allowlist itself did not change.
    @Test func changedRunJudgesStoreEntriesWhenTheStoreKindsChange() async throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write(
            "Sources/FabricStore/Files/StoreFileKind.swift", "/// Kinds.\npackage enum StoreFileKind {\n    case inbox\n}\n")
        try root.write(
            "Tests/FabricStoreTests/KillTests.swift",
            "import Darwin\n\n/// Kills.\nfunc killInbox(_ pid: pid_t) {\n    kill(pid, SIGKILL)\n}\n")
        try root.write(
            "scripts/allow/L25.txt",
            "Tests/FabricStoreTests/KillTests.swift:killInbox  # store:inbox: the inbox's one real kill\n")
        try await root.git(["init", "-q", "-b", "develop"])
        try await root.git(["add", "-A"])
        try await root.git(["commit", "-q", "-m", "base"])
        try root.write(
            "Sources/FabricStore/Files/StoreFileKind.swift",
            "/// Kinds.\npackage enum StoreFileKind {\n    case commandInbox\n}\n")

        // Act
        let result = try await root.lint(["--rules", "L25", "--changed", "--base", "develop"])

        // Assert
        #expect(
            result.standardOutput
                == "L25 scripts/allow/L25.txt:1: allowlist entry Tests/FabricStoreTests/KillTests.swift:killInbox names store kind `inbox`, which is no case of StoreFileKind (commandInbox)\n")
        #expect(result.status == 1)
    }

    /// With `--changed`, the tag checks judge an allowlist only when it changed, as the engine judges stale entries.
    @Test func changedRunJudgesTagsOnlyOfAChangedAllowlist() async throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write(
            "Tests/FabricCoreTests/Oracle.swift", "import Foundation\n\n/// Runs.\nfunc run() throws {\n    try Process().run()\n}\n")
        try root.write("scripts/allow/L24.txt", "Tests/FabricCoreTests/Oracle.swift:run  # Python is the counterpart\n")
        try await root.git(["init", "-q", "-b", "develop"])
        try await root.git(["add", "-A"])
        try await root.git(["commit", "-q", "-m", "base"])
        try root.write("Tests/FabricCoreTests/Other.swift", "/// Nothing spawns here.\nlet other = 1\n")

        // Act
        let unchanged = try await root.lint(["--rules", "L24", "--changed", "--base", "develop"])
        try root.write("scripts/allow/L24.txt", "Tests/FabricCoreTests/Oracle.swift:run  # Python, the counterpart\n")
        let changed = try await root.lint(["--rules", "L24", "--changed", "--base", "develop"])

        // Assert
        #expect(unchanged.standardOutput.isEmpty)
        #expect(unchanged.status == 0)
        #expect(changed.standardOutput.hasPrefix("L24 scripts/allow/L24.txt:1: allowlist entry Tests/FabricCoreTests/Oracle.swift:run carries no tag of L24"))
        #expect(changed.status == 1)
    }
}
