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
    var testDescription: String { "\(tool) under \(rule)\(options.isEmpty ? "" : " " + options.joined(separator: " "))" }

    /// The tools the engine starts: SwiftPM's package dump (L1), swift-format (L10) and git (`--changed`).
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
    private func runLimited(limit: Int, root: URL, rules: String) throws -> ProcessResult {
        try Tooling.run(
            URL(filePath: "/bin/bash"),
            arguments: [
                "-c", "ulimit -n \(limit) && exec \"$0\" \"$@\"", Tooling.script("lint.sh").path(),
                "--root", root.path(), "--rules", rules,
            ])
    }

    /// Builds a root with `count` documented Swift files in FabricCore and the dispatch file with its template,
    /// which every rule but L6 and L10's swift-format part passes.
    private func makeLargeRoot(files count: Int) throws -> URL {
        let scratch = try Tooling.makeScratchDirectory()
        let root = scratch.appending(path: "root", directoryHint: .isDirectory)
        let sources = root.appending(path: "Sources/FabricCore", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        try (0..<count).forEach { index in
            let body = "/// Nothing.\nstruct File\(index) {}\n"
            try body.write(to: sources.appending(path: "File\(index).swift"), atomically: true, encoding: .utf8)
        }
        let dispatch = "/// Dispatches.\nlet role = 1\n"
        for path in ["Sources/Fabric/main.swift", "scripts/templates/main.swift"] {
            let file = root.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try dispatch.write(to: file, atomically: true, encoding: .utf8)
        }
        return root
    }

    /// A `PATH` folder whose `swift` answers the engine's four calls the way SwiftPM and swift-format do on a
    /// clean package: the package dump, an empty symbol graph, the format configuration and a lint without
    /// diagnostics.
    private func makeSwiftStandIn() throws -> URL {
        let folder = try Tooling.makeScratchDirectory()
        let graphs = folder.appending(path: "graphs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: graphs, withIntermediateDirectories: true)
        try #"{"symbols":[]}"#.write(to: graphs.appending(path: "FabricCore.symbols.json"), atomically: true, encoding: .utf8)
        let program = """
            #!/bin/sh
            case " $* " in
                *" dump-package "*) echo '{"targets":[{"name":"Fabric","dependencies":[]},{"name":"FabricCore","dependencies":[]}]}' ;;
                *" dump-symbol-graph "*) echo 'Files written to \(graphs.path(percentEncoded: false))' ;;
                *" dump-configuration "*) echo '{"rules":{"NeverForceUnwrap":true}}' ;;
                *" lint "*) ;;
                *) exit 3 ;;
            esac

            """
        let stand = folder.appending(path: "swift")
        try program.write(to: stand, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stand.path())
        return folder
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
    func lintExitsWithAnInternalErrorWhenAToolFails(broken: BrokenTool) throws {
        // Arrange
        let fixture = Tooling.lintFixtures.appending(path: broken.fixture, directoryHint: .isDirectory)
        let root = try Tooling.copyToScratch(fixture)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let folder = try makeBrokenToolFolder(broken.tool)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = "\(folder.path()):\(ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")"

        // Act
        let result = try Tooling.run(
            Tooling.script("lint.sh"), arguments: ["--root", root.path(), "--rules", broken.rule] + broken.options,
            environment: ["PATH": path])

        // Assert
        #expect(result.status == 70)
        #expect(result.standardError.contains("lint: internal error: \(broken.tool) exited with status 2"))
        #expect(!result.standardError.contains("lint: clean"))
    }

    /// A descriptor limit below what the script needs is refused instead of producing a hollow "clean" run.
    @Test func lintRefusesToRunUnderADescriptorLimitThatCannotHoldItsRedirections() throws {
        // Arrange
        let fixture = Tooling.lintFixtures.appending(path: "L4/bad-print", directoryHint: .isDirectory)
        let root = try Tooling.copyToScratch(fixture)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

        // Act
        let result = try runLimited(limit: 16, root: root, rules: "L4")

        // Assert
        #expect(result.status == 70)
        #expect(result.standardOutput.isEmpty)
        #expect(result.standardError.contains("lint: internal error: ulimit -n is 16, lint needs at least 24"))
    }

    /// A worker of the engine that dies takes its files' findings with it, so the run ends with the internal-error
    /// status instead of reporting fewer findings or clean.
    @Test func lintExitsWithAnInternalErrorWhenAnEngineWorkerIsKilled() throws {
        // Arrange
        let fixture = Tooling.lintFixtures.appending(path: "L4/bad-print", directoryHint: .isDirectory)
        let root = try Tooling.copyToScratch(fixture)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

        // Act
        let result = try Tooling.run(
            Tooling.script("lint.sh"), arguments: ["--root", root.path(), "--rules", "L4"],
            environment: ["FABRIC_LINT_KILL_WORKER": "0"])

        // Assert
        #expect(result.status == 70)
        #expect(result.standardOutput.isEmpty)
        #expect(result.standardError.contains("lint: internal error: worker 0 was killed by signal 9"))
        #expect(!result.standardError.contains("lint: clean"))
    }

    /// The engine reads every file once and starts the same tools however many files the tree holds: a root of 10
    /// files and one of 300 report the same tool count and a read count equal to their Swift files.
    @Test func lintReadsEachFileOnceAndStartsTheSameToolsForTenAndThreeHundredFiles() throws {
        // Arrange
        let small = try makeLargeRoot(files: 10)
        let large = try makeLargeRoot(files: 300)
        let standIns = try makeSwiftStandIn()
        let path = "\(standIns.path(percentEncoded: false)):\(ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")"

        // Act
        let smallRun = try Tooling.run(
            Tooling.script("lint.sh"), arguments: ["--root", small.path(percentEncoded: false)], environment: ["PATH": path])
        let largeRun = try Tooling.run(
            Tooling.script("lint.sh"), arguments: ["--root", large.path(percentEncoded: false)], environment: ["PATH": path])

        // Assert
        #expect(smallRun.status == 0)
        #expect(largeRun.status == 0)
        #expect(smallRun.standardOutput.isEmpty)
        #expect(smallRun.standardError.contains("lint: read 11 files once, started 5 tools\n"))
        #expect(largeRun.standardError.contains("lint: read 301 files once, started 5 tools\n"))
    }
}
