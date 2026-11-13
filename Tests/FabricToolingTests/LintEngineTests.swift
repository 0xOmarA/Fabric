import FabricTestScratchTesting
import Foundation
import Testing

/// A scratch repository root that a test fills file by file before linting it.
struct LintRoot {
    /// The root folder.
    let url: URL

    /// Makes an empty root in the test's scratch scope.
    static func make() throws -> LintRoot {
        let url = try Tooling.makeScratchDirectory().appending(path: "root", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return LintRoot(url: url)
    }

    /// Writes `text` to the root-relative `path`, creating its folders.
    func write(_ path: String, _ text: String) throws {
        let file = url.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    /// Runs `scripts/lint.sh` on this root with `arguments` after `--root`.
    func lint(_ arguments: [String], environment: [String: String] = [:]) async throws -> ProcessResult {
        try await Tooling.run(
            Tooling.script("lint.sh"), arguments: ["--root", url.path(percentEncoded: false)] + arguments,
            environment: environment)
    }

    /// Runs git in the root with the fixed identity and configuration of ``Tooling/gitIsolation``, failing the
    /// test's setup when git fails.
    func git(_ arguments: [String]) async throws {
        let result = try await Tooling.run(URL(filePath: "/usr/bin/git"), arguments: ["-C", url.path(percentEncoded: false)] + arguments)
        guard result.status == 0 else {
            throw ToolingError.scratchSetupFailed("git \(arguments.joined(separator: " ")): \(result.standardError)")
        }
    }
}

/// One case of the allowlist and debt mechanics, run on the fixture rule L91 (`forbiddenCall(<name>)` in Sources).
struct ListCase: Sendable, CustomTestStringConvertible {
    /// What the case shows, for the test report.
    let testDescription: String
    /// `scripts/allow/L91.txt`, or nil for no file.
    let allow: String?
    /// `scripts/debt/L91.txt`, or nil for no file.
    let debt: String?
    /// The exact standard output expected.
    let output: String
    /// The exit status expected.
    let status: Int32

    /// The cases, each on the same two files: A.swift calls alpha and beta, B.swift calls nothing.
    static let all: [ListCase] = [
        ListCase(
            testDescription: "without lists every call is a finding", allow: nil, debt: nil,
            output: "L91 Sources/FabricCore/A.swift:1: forbiddenCall(alpha)\nL91 Sources/FabricCore/A.swift:2: forbiddenCall(beta)\n",
            status: 1),
        ListCase(
            testDescription: "a path entry with a reason lifts every finding of its file",
            allow: "Sources/FabricCore/A.swift  # the fixture needs both calls\n", debt: nil, output: "", status: 0),
        ListCase(
            testDescription: "a symbol entry lifts only its own symbol",
            allow: "# Comment lines and blank lines are no entries.\n\nSources/FabricCore/A.swift:alpha  # alpha is reviewed\n",
            debt: nil, output: "L91 Sources/FabricCore/A.swift:2: forbiddenCall(beta)\n", status: 1),
        ListCase(
            testDescription: "an entry without a reason is a finding of its own",
            allow: "Sources/FabricCore/A.swift\n", debt: nil,
            output: "L91 scripts/allow/L91.txt:1: allowlist entry Sources/FabricCore/A.swift has no reason; write `path[:symbol]  # reason`\n",
            status: 1),
        ListCase(
            testDescription: "an allowlist entry that lifts nothing is stale",
            allow: "Sources/FabricCore/A.swift  # both calls\nSources/FabricCore/B.swift  # nothing left here\n", debt: nil,
            output: "L91 scripts/allow/L91.txt:2: stale allowlist entry Sources/FabricCore/B.swift: it lifts no finding of L91; delete it\n",
            status: 1),
        ListCase(
            testDescription: "debt lifts its findings and paid debt is stale",
            allow: nil, debt: "Sources/FabricCore/A.swift  # converted by package X\nSources/FabricCore/B.swift:gamma  # converted by package Y\n",
            output: "L91 scripts/debt/L91.txt:2: stale debt entry Sources/FabricCore/B.swift:gamma: the debt is paid; delete it\n",
            status: 1),
        ListCase(
            testDescription: "a folder entry is refused for a rule of files",
            allow: "Sources/FabricCore/  # the whole target\n", debt: nil,
            output: "L91 scripts/allow/L91.txt:1: allowlist entry Sources/FabricCore/ names a folder; L91 takes files only\n",
            status: 1),
    ]
}

/// The engine of `scripts/lint.sh` (scripts/lint/engine.pl): its walk, its guards, the order of its findings and
/// the allowlist, debt and `--changed` mechanics that every rule module can declare.
@Suite(.scratchDirectory)
struct LintEngineTests {
    /// The fixture rule modules of these tests.
    private static let fixtureRules = Tooling.lintFixtures.deletingLastPathComponent()
        .appending(path: "lint-engine/rules", directoryHint: .isDirectory)

    /// The walk excludes Fixtures folders by their path inside the root, so a root that itself lies in a folder
    /// called Fixtures is still scanned (the former script excluded every file of such a root and printed clean).
    @Test func lintScansARootThatLiesInsideAFixturesFolder() async throws {
        // Arrange
        let root = LintRoot(
            url: try Tooling.makeScratchDirectory().appending(path: "Fixtures/root", directoryHint: .isDirectory))
        try root.write("Sources/FabricCore/Log.swift", "/// Prints.\nfunc log() { print(\"x\") }\n")
        try root.write("Sources/FabricCore/Fixtures/Skipped.swift", "func skipped() { print(\"x\") }\n")

        // Act
        let result = try await root.lint(["--rules", "L4"])

        // Assert
        #expect(result.status == 1)
        #expect(
            result.standardOutput
                == "L4 Sources/FabricCore/Log.swift:2: forbidden logging call, use os.Logger through Log (BB 7)\n")
        #expect(result.standardError.contains("lint: read 1 files once, started 0 tools"))
    }

    /// A rule that examined no file while the folder it guards holds Swift files has proved nothing, so the run
    /// ends with the internal-error status instead of clean.
    @Test func lintRefusesARuleThatExaminedNoFileWhileItsFolderHoldsSwiftFiles() async throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write("Sources/FabricCore/Plain.swift", "/// Nothing.\nstruct Plain {}\n")

        // Act
        let result = try await root.lint(["--rules", "L90", "--rule-dir", Self.fixtureRules.path(percentEncoded: false)])

        // Assert
        #expect(result.status == 70)
        #expect(result.standardError.contains("lint: internal error: rule L90 examined no file although Sources holds Swift files"))
        #expect(!result.standardError.contains("lint: clean"))
    }

    /// Findings print in the order of the former script whichever worker read the file: each check of a rule
    /// goes over every file in path order before the next check starts.
    @Test func lintPrintsEachCheckOverEveryFileInPathOrderBeforeTheNextCheck() async throws {
        // Arrange
        let root = try LintRoot.make()
        let names = (10..<22).map { "File\($0)" }
        for name in names {
            try root.write("Sources/FabricCore/\(name).swift", "func \(name)() {\n    print(Date())\n}\n")
        }
        let printMessage = "forbidden logging call, use os.Logger through Log (BB 7)"
        let dateMessage = "wall-clock Date outside FabricPresentation, FabricUI and log export (Law 14)"
        let expected =
            names.map { "L4 Sources/FabricCore/\($0).swift:2: \(printMessage)\n" }.joined()
            + names.map { "L4 Sources/FabricCore/\($0).swift:2: \(dateMessage)\n" }.joined()

        // Act
        let result = try await root.lint(["--rules", "L4"])

        // Assert
        #expect(result.status == 1)
        #expect(result.standardOutput == expected)
        #expect(result.standardError.contains("lint: 24 finding(s)"))
    }

    /// Allowlist and debt entries lift findings by path and symbol; an entry without a reason, a stale entry and a
    /// folder entry for a rule of files are findings of the rule.
    @Test(arguments: ListCase.all)
    func listMechanicsDecideEachCase(listCase: ListCase) async throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write("Sources/FabricCore/A.swift", "forbiddenCall(alpha)\nforbiddenCall(beta)\n")
        try root.write("Sources/FabricCore/B.swift", "let clean = 1\n")
        if let allow = listCase.allow { try root.write("scripts/allow/L91.txt", allow) }
        if let debt = listCase.debt { try root.write("scripts/debt/L91.txt", debt) }

        // Act
        let result = try await root.lint(["--rules", "L91", "--rule-dir", Self.fixtureRules.path(percentEncoded: false)])

        // Assert
        #expect(result.standardOutput == listCase.output)
        #expect(result.status == listCase.status)
    }

    /// `--changed` hands per-file rules only the files that differ from the base's merge base, untracked ones
    /// included; an unchanged file with the same violation is not read. Three tools run: `git merge-base --all`
    /// (one merge base, so `git diff --merge-base` as ever), the diff and the untracked files.
    @Test func changedScanReadsOnlyTheFilesThatDifferFromTheBase() async throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write("Sources/FabricCore/A.swift", "func a() { print(1) }\n")
        try root.write("Sources/FabricCore/B.swift", "func b() { print(2) }\n")
        try await root.git(["init", "-q", "-b", "develop"])
        try await root.git(["add", "-A"])
        try await root.git(["commit", "-q", "-m", "base"])
        try await root.git(["checkout", "-q", "-b", "work"])
        try root.write("Sources/FabricCore/B.swift", "func b() {\n    print(3)\n}\n")
        try root.write("Sources/FabricCore/C.swift", "func c() { print(4) }\n")
        let message = "forbidden logging call, use os.Logger through Log (BB 7)"

        // Act
        let result = try await root.lint(["--rules", "L4", "--changed", "--base", "develop"])

        // Assert
        #expect(
            result.standardOutput
                == "L4 Sources/FabricCore/B.swift:2: \(message)\nL4 Sources/FabricCore/C.swift:1: \(message)\n")
        #expect(result.status == 1)
        #expect(result.standardError.contains("lint: read 2 files once, started 3 tools"))
    }

    /// A branch with two merge bases with the base (it took in another branch and the base, and the base took in that
    /// branch later) is compared with the newest merge base on the base's first-parent line: the branch's own change is
    /// read and reported, a violation the base made after the branch took it in is not, and the run is no internal
    /// error, where `git diff --merge-base` refuses such a branch.
    @Test func changedScanOfABranchWithTwoMergeBasesComparesWithTheBasesFirstParentLine() async throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write("Sources/FabricCore/A.swift", "func a() {}\n")
        try await root.git(["init", "-q", "-b", "develop"])
        try await root.git(["add", "-A"])
        try await root.git(["commit", "-q", "-m", "base"])
        try await root.git(["checkout", "-q", "-b", "side"])
        try root.write("Sources/FabricCore/S.swift", "func s() {}\n")
        try await root.git(["add", "-A"])
        try await root.git(["commit", "-q", "-m", "side"])
        try await root.git(["checkout", "-q", "-b", "work"])
        try root.write("Sources/FabricCore/W.swift", "func w() { print(1) }\n")
        try await root.git(["add", "-A"])
        try await root.git(["commit", "-q", "-m", "work"])
        try await root.git(["checkout", "-q", "develop"])
        try root.write("Sources/FabricCore/D.swift", "func d() {}\n")
        try await root.git(["add", "-A"])
        try await root.git(["commit", "-q", "-m", "develop"])
        try await root.git(["checkout", "-q", "work"])
        try await root.git(["merge", "-q", "--no-edit", "develop"])
        try await root.git(["checkout", "-q", "develop"])
        try await root.git(["merge", "-q", "--no-edit", "side"])
        try root.write("Sources/FabricCore/D.swift", "func d() { print(2) }\n")
        try await root.git(["commit", "-q", "-am", "develop after"])
        try await root.git(["checkout", "-q", "work"])
        let message = "forbidden logging call, use os.Logger through Log (BB 7)"

        // Act
        let result = try await root.lint(["--rules", "L4", "--changed", "--base", "develop"])

        // Assert
        #expect(result.standardOutput == "L4 Sources/FabricCore/W.swift:1: \(message)\n")
        #expect(result.status == 1)
        #expect(!result.standardError.contains("internal error"))
    }
}
