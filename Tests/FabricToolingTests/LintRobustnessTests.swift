import FabricTestScratchTesting
import Foundation
import Testing

/// One external tool that `scripts/lint.sh` relies on, replaced by a stand-in that always fails.
struct BrokenTool: Sendable, CustomTestStringConvertible {
    /// The command name that is shadowed on `PATH`.
    let tool: String
    /// The rule that uses the tool.
    let rule: String
    /// The violating fixture the rule would otherwise report.
    let fixture: String
    /// Options besides `--root` and `--rules` that make the engine start the tool.
    let options: [String]
    /// The name shown in the test report.
    var testDescription: String {
        "\(tool) under \(rule)\(options.isEmpty ? "" : " " + options.joined(separator: " "))"
    }

    static let all: [BrokenTool] = [
        BrokenTool(tool: "swift", rule: "L1", fixture: "L1/bad-framework", options: []),
        BrokenTool(tool: "swift", rule: "L10", fixture: "L10/bad-force-unwrap", options: []),
        BrokenTool(tool: "git", rule: "L4", fixture: "L4/bad-print", options: ["--changed"]),
    ]
}

/// `scripts/lint.sh` must never turn trouble in its own tooling into a clean result, and its work (files read,
/// tools started) must not grow with the tree except by the files themselves.
@Suite(.scratchDirectory)
struct LintRobustnessTests {
    /// Runs the lint script under a descriptor limit; the limit applies to the script and all its children.
    private func runLimited(limit: Int, root: URL, rules: String) async throws -> ProcessResult {
        try await Tooling.run(
            URL(filePath: "/bin/bash"),
            arguments: [
                "-c", "ulimit -n \(limit) && exec \"$0\" \"$@\"", Tooling.script("lint.sh").path(),
                "--root", root.path(), "--rules", rules,
            ])
    }

    /// A folder holding a `PATH` stand-in for `tool` that exits with status 2.
    private func makeBrokenToolFolder(_ tool: String) throws -> URL {
        let folder = try Tooling.makeScratchDirectory()
        let stand = folder.appending(path: tool)
        try "#!/bin/sh\nexit 2\n".write(to: stand, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stand.path())
        return folder
    }

    /// A rule whose tool fails has found nothing it can vouch for, so the run ends with the internal-error status.
    @Test(arguments: BrokenTool.all)
    func lintExitsWithAnInternalErrorWhenAToolFails(broken: BrokenTool) async throws {
        let fixture = Tooling.lintFixtures.appending(path: broken.fixture, directoryHint: .isDirectory)
        let root = try Tooling.copyToScratch(fixture)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let folder = try makeBrokenToolFolder(broken.tool)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = "\(folder.path()):\(ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")"

        let result = try await Tooling.run(
            Tooling.script("lint.sh"),
            arguments: ["--root", root.path(), "--rules", broken.rule] + broken.options,
            environment: ["PATH": path])

        #expect(result.status == 70)
        #expect(result.standardError.contains("lint: internal error: \(broken.tool) exited with status 2"))
        #expect(!result.standardError.contains("lint: clean"))
    }

    /// A descriptor limit below what the script needs is refused instead of producing a hollow "clean" run.
    @Test func lintRefusesToRunUnderADescriptorLimitThatCannotHoldItsRedirections() async throws {
        let fixture = Tooling.lintFixtures.appending(path: "L4/bad-print", directoryHint: .isDirectory)
        let root = try Tooling.copyToScratch(fixture)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

        let result = try await runLimited(limit: 16, root: root, rules: "L4")

        #expect(result.status == 70)
        #expect(result.standardOutput.isEmpty)
        #expect(result.standardError.contains("lint: internal error: ulimit -n is 16, lint needs at least 24"))
    }

    /// A worker of the engine that dies takes its files' findings with it, so the run ends with the internal-error
    /// status instead of reporting fewer findings or clean.
    @Test func lintExitsWithAnInternalErrorWhenAnEngineWorkerIsKilled() async throws {
        let fixture = Tooling.lintFixtures.appending(path: "L4/bad-print", directoryHint: .isDirectory)
        let root = try Tooling.copyToScratch(fixture)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

        let result = try await Tooling.run(
            Tooling.script("lint.sh"), arguments: ["--root", root.path(), "--rules", "L4"],
            environment: ["FABRIC_LINT_KILL_WORKER": "0"])

        #expect(result.status == 70)
        #expect(result.standardOutput.isEmpty)
        #expect(result.standardError.contains("lint: internal error: worker 0 was killed by signal 9"))
        #expect(!result.standardError.contains("lint: clean"))
    }

    /// Runs `scripts/lint.sh` on `root` with the given arguments after `--root`.
    private func lint(_ root: URL, _ arguments: [String], environment: [String: String] = [:]) async throws -> ProcessResult {
        try await Tooling.run(Tooling.script("lint.sh"), arguments: ["--root", root.path()] + arguments, environment: environment)
    }

    /// Writes an executable `swift` stand-in with the given body into a fresh `PATH` folder and returns the `PATH`
    /// value that puts it first.
    private func swiftStandIn(_ body: String) throws -> String {
        let folder = try Tooling.makeScratchDirectory()
        let stand = folder.appending(path: "swift")
        try ("#!/bin/bash\n" + body + "\n").write(to: stand, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stand.path())
        return "\(folder.path(percentEncoded: false)):\(ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")"
    }

    /// A Sources folder the package description has no target for would be judged against no dependencies at all,
    /// and a dump whose format lost the target names would do that for every folder, so it is an internal error.
    @Test func lintFailsWhenThePackageDescriptionHasNoTargetForASourcesFolder() async throws {
        let root = try Tooling.copyToScratch(Tooling.lintFixtures.appending(path: "L1/good", directoryHint: .isDirectory))
        try #"{"name":"Fixture","targets":[{"name":"FabricJSON","type":"regular","dependencies":[]}]}"#
            .write(to: root.appending(path: "package.json"), atomically: true, encoding: .utf8)

        let result = try await lint(root, ["--rules", "L1"] + LintFixture.inputArguments(root: root))

        #expect(result.status == 70)
        #expect(result.standardOutput.isEmpty)
        #expect(result.standardError.contains("lint: internal error: Sources/FabricCore has no target in the package description\n"))
    }

    /// swift-format checks the files on every core and prints them in whatever order they finish, so L10 puts its
    /// lines in path, line and column order (numbers as numbers), and it runs with the pretty-printer off.
    @Test func lintPrintsSwiftFormatFindingsInPathLineAndColumnOrder() async throws {
        let root = try Tooling.copyToScratch(Tooling.lintFixtures.appending(path: "L10/good", directoryHint: .isDirectory))
        let log = try Tooling.makeScratchDirectory().appending(path: "swift.log").path(percentEncoded: false)
        let path = try swiftStandIn("""
            case "$2" in
                dump-configuration) echo '{"rules":{"NeverForceUnwrap":false}}' ;;
                lint)
                    echo "$*" >> '\(log)'
                    sources="${@: -1}"
                    for location in B.swift:2:1 A.swift:10:3 A.swift:9:12 A.swift:9:7; do
                        echo "$sources/FabricCore/$location: error: [NeverForceUnwrap] do not force unwrap"
                    done
                    exit 1 ;;
                *) exit 3 ;;
            esac
            """)

        let result = try await lint(root, ["--rules", "L10"], environment: ["PATH": path])
        let calls = try String(contentsOfFile: log, encoding: .utf8)

        #expect(result.status == 1)
        #expect(result.standardOutput == [
            "A.swift:9:7", "A.swift:9:12", "A.swift:10:3", "B.swift:2:1",
        ].map { "L10 Sources/FabricCore/\($0): error: [NeverForceUnwrap] do not force unwrap\n" }.joined())
        #expect(calls.hasPrefix("format lint --strict --parallel --debug-disable-pretty-print --configuration "))
    }
}
