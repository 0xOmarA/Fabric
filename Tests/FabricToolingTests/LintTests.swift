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

    /// Fixtures whose folder name starts with `prefix`, in a stable order.
    static func discover(prefix: String) -> [LintFixture] {
        let manager = FileManager.default
        return rules.flatMap { rule -> [LintFixture] in
            let ruleFolder = Tooling.lintFixtures.appending(path: rule, directoryHint: .isDirectory)
            let names = (try? manager.contentsOfDirectory(atPath: ruleFolder.path())) ?? []
            return names.filter { $0.hasPrefix(prefix) }.sorted().map {
                LintFixture(
                    rule: rule, name: $0, directory: ruleFolder.appending(path: $0, directoryHint: .isDirectory))
            }
        }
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

    /// Fixtures that violate their rule.
    static let violating: [LintFixture] = discover(prefix: "bad")
    /// Fixtures that satisfy their rule, including its edge cases.
    static let conforming: [LintFixture] = discover(prefix: "good")
}

/// The fixtures of `scripts/lint.sh`: one violating and one conforming root per rule.
@Suite(.scratchDirectory)
struct LintFixtureTests {
    /// Every `bad*` fixture must make its own rule fail with exit 1 and a finding that carries the rule id.
    @Test(arguments: LintFixture.violating)
    func lintRejectsEachRuleOnItsFixture(fixture: LintFixture) async throws {
        // Arrange
        let root = try Tooling.copyToScratch(fixture.directory)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

        let inputs = try LintFixture.inputArguments(root: root)

        // Act
        let result = try await Tooling.run(
            Tooling.script("lint.sh"), arguments: ["--root", root.path(), "--rules", fixture.rule] + inputs)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardOutput.hasPrefix("\(fixture.rule) "))
        #expect(result.standardError.contains("finding(s)"))
    }

    /// Guards against false positives: the `good*` fixtures hold the edge cases a rule must tolerate and must
    /// lint clean.
    @Test(arguments: LintFixture.conforming)
    func lintAcceptsEachRuleOnItsConformingFixture(fixture: LintFixture) async throws {
        // Arrange
        let root = try Tooling.copyToScratch(fixture.directory)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

        let inputs = try LintFixture.inputArguments(root: root)

        // Act
        let result = try await Tooling.run(
            Tooling.script("lint.sh"), arguments: ["--root", root.path(), "--rules", fixture.rule] + inputs)

        // Assert
        #expect(result.status == 0)
        #expect(result.standardOutput.isEmpty)
        #expect(result.standardError.contains("lint: clean"))
    }

    /// Keeps the fixture set complete, so no rule module of the engine exists without both a failing and a passing
    /// example, and no fixture folder names a rule the engine does not have.
    @Test func everyLintRuleHasAViolatingAndAConformingFixture() async throws {
        // Arrange
        let listing = try await Tooling.run(Tooling.script("lint.sh"), arguments: ["--list-rules"])

        // Act
        let expected = Set(listing.standardOutput.split(separator: "\n").map(String.init))
        let violating = Set(LintFixture.violating.map(\.rule))
        let conforming = Set(LintFixture.conforming.map(\.rule))

        // Assert
        #expect(listing.status == 0)
        #expect(expected.contains("L1"))
        #expect(violating == expected)
        #expect(conforming == expected)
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
