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
    func lintRejectsEachRuleOnItsFixture(fixture: LintFixture) throws {
        // Arrange
        let root = try Tooling.copyToScratch(fixture.directory)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

        // Act
        let result = try Tooling.run(
            Tooling.script("lint.sh"), arguments: ["--root", root.path(), "--rules", fixture.rule])

        // Assert
        #expect(result.status == 1)
        #expect(result.standardOutput.hasPrefix("\(fixture.rule) "))
        #expect(result.standardError.contains("finding(s)"))
    }

    /// Guards against false positives: the `good*` fixtures hold the edge cases a rule must tolerate and must
    /// lint clean.
    @Test(arguments: LintFixture.conforming)
    func lintAcceptsEachRuleOnItsConformingFixture(fixture: LintFixture) throws {
        // Arrange
        let root = try Tooling.copyToScratch(fixture.directory)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

        // Act
        let result = try Tooling.run(
            Tooling.script("lint.sh"), arguments: ["--root", root.path(), "--rules", fixture.rule])

        // Assert
        #expect(result.status == 0)
        #expect(result.standardOutput.isEmpty)
        #expect(result.standardError.contains("lint: clean"))
    }

    /// Keeps the fixture set complete, so no rule module of the engine exists without both a failing and a passing
    /// example, and no fixture folder names a rule the engine does not have.
    @Test func everyLintRuleHasAViolatingAndAConformingFixture() throws {
        // Arrange
        let listing = try Tooling.run(Tooling.script("lint.sh"), arguments: ["--list-rules"])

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
    @Test func lintNamesTheRuleAndLocationOfEachFindingInTheRightFile() throws {
        // Arrange
        let fixture = Tooling.lintFixtures.appending(path: "L5/bad-reveal", directoryHint: .isDirectory)
        let root = try Tooling.copyToScratch(fixture)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

        // Act
        let result = try Tooling.run(
            Tooling.script("lint.sh"), arguments: ["--root", root.path(), "--rules", "L5"])

        // Assert
        #expect(
            result.standardOutput
                == "L5 Sources/FabricSync/Sync.swift:2: reveal or withSecretBytes call outside scripts/reveal-allowlist.txt (BB 7.3)\n"
        )
    }

    /// A misspelt rule id must fail with the usage status instead of running nothing and reading as clean.
    @Test func lintRejectsAnUnknownRule() throws {
        // Arrange
        let fixture = Tooling.lintFixtures.appending(path: "L4/bad-print", directoryHint: .isDirectory)
        let root = try Tooling.copyToScratch(fixture)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

        // Act
        let result = try Tooling.run(
            Tooling.script("lint.sh"), arguments: ["--root", root.path(), "--rules", "L4,L404"])

        // Assert
        #expect(result.status == 64)
        #expect(result.standardOutput.isEmpty)
        #expect(result.standardError.contains("lint: unknown rule L404"))
    }

    /// A misspelt option must fail with the usage status instead of silently linting the whole repository.
    @Test func lintRejectsUnknownArguments() throws {
        // Arrange
        let arguments = ["--no-such-option"]

        // Act
        let result = try Tooling.run(Tooling.script("lint.sh"), arguments: arguments)

        // Assert
        #expect(result.status == 64)
        #expect(result.standardError.contains("unknown argument --no-such-option"))
    }
}
