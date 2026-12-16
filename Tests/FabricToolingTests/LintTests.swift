import FabricTestScratchTesting
import Foundation
import Testing

/// One fixture repository root for one lint rule.
struct LintFixture: Sendable, CustomTestStringConvertible {
    /// The rule id, for example `L5`.
    let rule: String
    /// The fixture folder name, for example `bad-consent`.
    let name: String
    /// The fixture root.
    let directory: URL

    /// The name shown in the test report.
    var testDescription: String { "\(rule)/\(name)" }

    /// The rule folders of the fixtures (`L1`, `L2`, ...), in the order of their numbers.
    static let rules: [String] = ((try? FileManager.default.contentsOfDirectory(atPath: Tooling.lintFixtures.path())) ?? [])
        .filter { $0.hasPrefix("L") && Int($0.dropFirst()) != nil }
        .sorted { (Int($0.dropFirst()) ?? 0) < (Int($1.dropFirst()) ?? 0) }

    /// Keep mandatory examples independent of discovery so a missing directory still fails the suite.
    /// Every fixture of these rules carries the complete expected diagnostic, including line numbers.
    static let required = [
        "L23": [
            "bad-task-group", "bad-discarding-task-group", "bad-async-let", "bad-continuation", "bad-async-stream",
            "bad-for-await-stream", "bad-dispatch-source", "bad-async-after", "bad-url-session", "bad-notification-center",
            "bad-workspace", "bad-callback-after-external-wait", "bad-debt-without-owner", "bad-debt-unknown-owner",
            "bad-debt-grown-in-file", "bad-debt-paid", "good", "good-debt-and-allowlist",
        ],
        "L24": [
            "bad-process", "bad-test-support-target", "bad-exit-test", "bad-own-server", "bad-real-long-poll",
            "bad-open-application", "bad-max-servers", "bad-untagged-entry", "bad-debt-unknown-owner", "good",
        ],
        "L25": [
            "bad-crash-points-arm", "bad-crash-points-parse", "bad-terminate", "bad-crash-at", "bad-kill-sigkill",
            "bad-kill-verb-parameters", "bad-system-host-kill", "bad-managed-process-kill", "bad-process-terminate",
            "bad-two-account-store-kills", "bad-unknown-store-kind", "bad-untagged-entry", "good",
        ],
        "L26": [
            "bad-order-front", "bad-modal", "bad-app-windows", "bad-activate", "bad-pasteboard", "bad-defer-false",
            "bad-screens", "bad-untagged-entry", "good",
        ],
        "L27": [
            "bad-test-vfs", "bad-store-templates", "bad-crash-scope-actions", "bad-test-support-import", "bad-new-target",
            "bad-untagged-entry", "good",
        ],
        "L40": ["bad-window", "bad-sheet", "bad-popover", "bad-prompt", "bad-swiftui", "bad-untagged-entry", "good"],
        "L41": [
            "bad-real-engine", "bad-sounds", "bad-capture", "bad-untagged-entry", "bad-approval", "bad-prompts",
            "bad-production-beep", "bad-script-capture", "bad-preflighted", "good",
        ],
        "L42": ["bad-helper", "bad-replaced-seam", "bad-subject", "bad-untagged-entry", "good"],
        "L44": ["bad-control", "bad-custom-actions", "bad-untagged-entry", "good"],
        "L45": ["bad-focus", "bad-global-input", "bad-xcui", "good", "real-pointer-exception", "real-pointer-unchecked"],
        "L47": ["bad", "good"],
        "L48": ["bad", "good"],
        "L50": ["bad", "good", "good-no-list"],
        "L52": ["bad", "good"],
    ]

    /// Time rules give each violation a numbered site. Their good examples need no findings file.
    static let timeRules: Set<String> = ["L17", "L18", "L19", "L28"]

    static let all = rules.flatMap { rule -> [LintFixture] in
        let folder = Tooling.lintFixtures.appending(path: rule, directoryHint: .isDirectory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names.filter { name in
            !name.hasPrefix(".") && (required[rule] != nil || name.hasPrefix("good") || name.hasPrefix("bad"))
        }.sorted().map { name in
            LintFixture(rule: rule, name: name, directory: folder.appending(path: name, directoryHint: .isDirectory))
        }
    }

    func expectedFindings() throws -> String? {
        guard Self.required[rule] != nil || (Self.timeRules.contains(rule) && name.hasPrefix("bad")) else { return nil }
        return try String(contentsOf: directory.appending(path: "expected-findings.txt"), encoding: .utf8)
    }

    /// The lint options that hand a copied fixture's checked-in SwiftPM output to the engine, so no fixture compiles
    /// a manifest or builds a module: `package.json` (an excerpt of `swift package dump-package`: the package name,
    /// tools version and each target's name, type and dependencies) goes to `--package-json` for L1, and the folder
    /// `symbolgraphs` (the graphs `swiftc` wrote with the `-emit-symbol-graph` swift settings of Package.swift) to
    /// `--symbol-graphs` for L6. A graph names its sources by absolute URI, so the checked-in copies hold `@ROOT@`
    /// for the fixture root, which this replaces with the copy's resolved path.
    static func inputArguments(root: URL) throws -> [String] {
        let manager = FileManager.default
        var rootPath = root.resolvingSymlinksInPath().path(percentEncoded: false)
        if rootPath.hasSuffix("/") { rootPath.removeLast() }
        var arguments: [String] = []
        let description = root.appending(path: "package.json")
        if manager.fileExists(atPath: description.path(percentEncoded: false)) {
            arguments += ["--package-json", description.path(percentEncoded: false)]
        }
        let graphs = root.appending(path: "symbolgraphs", directoryHint: .isDirectory)
        if let names = try? manager.contentsOfDirectory(atPath: graphs.path(percentEncoded: false)) {
            for name in names where name.hasSuffix(".symbols.json") {
                let graph = graphs.appending(path: name)
                let text = try String(contentsOf: graph, encoding: .utf8)
                try text.replacingOccurrences(of: "@ROOT@", with: rootPath).write(to: graph, atomically: true, encoding: .utf8)
            }
            arguments += ["--symbol-graphs", graphs.path(percentEncoded: false)]
        }
        return arguments
    }
}

/// Run lint once per fixture. The exit status, summary and exact findings describe the same invocation.
@Suite(.scratchDirectory)
struct LintFixtureTests {
    @Test(arguments: LintFixture.all)
    func lintReportsExpectedFindings(fixture: LintFixture) async throws {
        // Arrange
        let root = try Tooling.copyToScratch(fixture.directory)
        let inputs = try LintFixture.inputArguments(root: root)
        let expected = try fixture.expectedFindings()

        // Act
        let result = try await Tooling.run(
            Tooling.script("lint.sh"), arguments: ["--root", root.path(percentEncoded: false), "--rules", fixture.rule] + inputs)

        // Assert
        if let expected {
            #expect(result.standardOutput == expected)
            #expect(result.status == (expected.isEmpty ? 0 : 1))
        }
        if fixture.name.hasPrefix("bad") {
            #expect(result.status == 1)
            #expect(result.standardOutput.hasPrefix("\(fixture.rule) "))
            #expect(result.standardError.contains("finding(s)"))
        } else if fixture.name.hasPrefix("good") {
            #expect(result.status == 0)
            #expect(result.standardOutput.isEmpty)
            #expect(result.standardError.contains("lint: clean"))
        }
    }

    /// Every rule needs a passing and failing example, and the required regression cases must still run.
    @Test func everyLintRuleHasAViolatingAndAConformingFixture() async throws {
        // Arrange
        let listing = try await Tooling.run(Tooling.script("lint.sh"), arguments: ["--list-rules"])
        let fixtures = LintFixture.all

        // Act
        let expected = Set(listing.standardOutput.split(separator: "\n").map(String.init))
        let violating = Set(fixtures.filter { $0.name.hasPrefix("bad") }.map(\.rule))
        let conforming = Set(fixtures.filter { $0.name.hasPrefix("good") }.map(\.rule))
        let required = LintFixture.required.flatMap { rule, names in names.map { "\(rule)/\($0)" } }
        let missing = Set(required).subtracting(fixtures.map(\.testDescription))

        // Assert
        #expect(listing.status == 0)
        #expect(expected.contains("L1"))
        #expect(violating == expected)
        #expect(conforming == expected)
        #expect(LintFixture.timeRules.isSubset(of: violating))
        #expect(missing == [])
    }

    /// Pins the exact finding format (rule, repository-relative path, line, message) that the rest of the
    /// tooling parses.
    @Test func lintNamesTheRuleAndLocationOfEachFindingInTheRightFile() async throws {
        // Arrange
        let fixture = Tooling.lintFixtures.appending(path: "L5/bad-reveal", directoryHint: .isDirectory)
        let root = try Tooling.copyToScratch(fixture)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

        // Act
        let result = try await Tooling.run(
            Tooling.script("lint.sh"), arguments: ["--root", root.path(), "--rules", "L5"])

        // Assert
        #expect(
            result.standardOutput
                == "L5 Sources/FabricSync/Sync.swift:2: reveal or withSecretBytes call outside scripts/reveal-allowlist.txt (BB 7.3)\n"
        )
    }

    /// A misspelt rule id must fail with the usage status instead of running nothing and reading as clean.
    @Test func lintRejectsAnUnknownRule() async throws {
        // Arrange
        let fixture = Tooling.lintFixtures.appending(path: "L4/bad-print", directoryHint: .isDirectory)
        let root = try Tooling.copyToScratch(fixture)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

        // Act
        let result = try await Tooling.run(
            Tooling.script("lint.sh"), arguments: ["--root", root.path(), "--rules", "L4,L404"])

        // Assert
        #expect(result.status == 64)
        #expect(result.standardOutput.isEmpty)
        #expect(result.standardError.contains("lint: unknown rule L404"))
    }

    /// `--skip-rules` takes rules out of the selection (scripts/test.sh lints every rule but L6 before its build), so
    /// a skipped rule's violation is not reported while the rules left are still run.
    @Test func lintLeavesOutTheRulesItIsToldToSkip() async throws {
        // Arrange
        let fixture = Tooling.lintFixtures.appending(path: "L4/bad-print", directoryHint: .isDirectory)
        let root = try Tooling.copyToScratch(fixture)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

        // Act
        let skipped = try await Tooling.run(
            Tooling.script("lint.sh"), arguments: ["--root", root.path(), "--rules", "L4,L5", "--skip-rules", "L4"])
        let kept = try await Tooling.run(
            Tooling.script("lint.sh"), arguments: ["--root", root.path(), "--rules", "L4,L5", "--skip-rules", "L5"])

        // Assert
        #expect(skipped.status == 0)
        #expect(skipped.standardOutput.isEmpty)
        #expect(skipped.standardError.contains("lint: clean"))
        #expect(kept.status == 1)
        #expect(kept.standardOutput.hasPrefix("L4 "))
    }

    /// A misspelt rule to skip must fail with the usage status instead of skipping nothing.
    @Test func lintRejectsAnUnknownRuleToSkip() async throws {
        // Arrange
        let fixture = Tooling.lintFixtures.appending(path: "L4/bad-print", directoryHint: .isDirectory)
        let root = try Tooling.copyToScratch(fixture)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

        // Act
        let result = try await Tooling.run(
            Tooling.script("lint.sh"), arguments: ["--root", root.path(), "--rules", "L4", "--skip-rules", "L6x"])

        // Assert
        #expect(result.status == 64)
        #expect(result.standardOutput.isEmpty)
        #expect(result.standardError.contains("lint: unknown rule L6x"))
    }

    /// A misspelt option must fail with the usage status instead of silently linting the whole repository.
    @Test func lintRejectsUnknownArguments() async throws {
        // Arrange
        let arguments = ["--no-such-option"]

        // Act
        let result = try await Tooling.run(Tooling.script("lint.sh"), arguments: arguments)

        // Assert
        #expect(result.status == 64)
        #expect(result.standardError.contains("unknown argument --no-such-option"))
    }
}
