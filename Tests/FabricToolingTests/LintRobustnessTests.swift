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
    /// Whether the fixture's checked-in SwiftPM output is handed in (``LintFixture/inputArguments(root:)``), so the
    /// rule reads it instead of starting SwiftPM.
    let checkedInInputs: Bool

    /// The name shown in the test report.
    var testDescription: String {
        "\(tool) under \(rule)\(options.isEmpty ? "" : " " + options.joined(separator: " "))"
            + (checkedInInputs ? " with checked-in inputs" : "")
    }

    /// The tools the engine starts: SwiftPM's package dump (L1), the debug build that writes the symbol graphs (L6
    /// without a graph folder), jq over the graphs (L6), swift-format (L10) and git (`--changed`).
    static let all: [BrokenTool] = [
        BrokenTool(tool: "swift", rule: "L1", fixture: "L1/bad-framework", options: [], checkedInInputs: false),
        BrokenTool(tool: "swift", rule: "L6", fixture: "L6/bad", options: [], checkedInInputs: false),
        BrokenTool(tool: "jq", rule: "L6", fixture: "L6/bad", options: [], checkedInInputs: true),
        BrokenTool(tool: "swift", rule: "L10", fixture: "L10/bad-force-unwrap", options: [], checkedInInputs: false),
        BrokenTool(tool: "git", rule: "L4", fixture: "L4/bad-print", options: ["--changed"], checkedInInputs: false),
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
    /// clean package: the package dump, the debug build (which writes, for each folder of `Sources`, a graph whose one
    /// documented symbol lies in that folder into the root's `.build/symbolgraphs`, as Package.swift has the compiler
    /// do), the format configuration and a lint without diagnostics.
    private func makeSwiftStandIn() throws -> URL {
        let folder = try Tooling.makeScratchDirectory()
        let program = """
            #!/bin/bash
            case " $* " in
                *" dump-package "*) echo '{"targets":[{"name":"Fabric","dependencies":[]},{"name":"FabricCore","dependencies":[]}]}' ;;
                *" build "*)
                    root="$3"
                    mkdir -p "$root/.build/symbolgraphs" || exit 4
                    for target in "$root"/Sources/*/; do
                        target="$(basename "$target")"
                        printf '{"symbols":[{"kind":{"identifier":"swift.struct"},"pathComponents":["%s"],"docComment":{"lines":[]},"location":{"uri":"file://%s/Sources/%s/File.swift","position":{"line":0,"character":7}}}]}' \\
                            "$target" "$root" "$target" > "$root/.build/symbolgraphs/$target.symbols.json" || exit 4
                    done ;;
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
    func lintExitsWithAnInternalErrorWhenAToolFails(broken: BrokenTool) async throws {
        // Arrange
        let fixture = Tooling.lintFixtures.appending(path: broken.fixture, directoryHint: .isDirectory)
        let root = try Tooling.copyToScratch(fixture)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let inputs = broken.checkedInInputs ? try LintFixture.inputArguments(root: root) : []
        let folder = try makeBrokenToolFolder(broken.tool)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = "\(folder.path()):\(ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")"

        // Act
        let result = try await Tooling.run(
            Tooling.script("lint.sh"),
            arguments: ["--root", root.path(), "--rules", broken.rule] + broken.options + inputs,
            environment: ["PATH": path])

        // Assert
        #expect(result.status == 70)
        #expect(result.standardError.contains("lint: internal error: \(broken.tool) exited with status 2"))
        #expect(!result.standardError.contains("lint: clean"))
    }

    /// A descriptor limit below what the script needs is refused instead of producing a hollow "clean" run.
    @Test func lintRefusesToRunUnderADescriptorLimitThatCannotHoldItsRedirections() async throws {
        // Arrange
        let fixture = Tooling.lintFixtures.appending(path: "L4/bad-print", directoryHint: .isDirectory)
        let root = try Tooling.copyToScratch(fixture)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

        // Act
        let result = try await runLimited(limit: 16, root: root, rules: "L4")

        // Assert
        #expect(result.status == 70)
        #expect(result.standardOutput.isEmpty)
        #expect(result.standardError.contains("lint: internal error: ulimit -n is 16, lint needs at least 24"))
    }

    /// A worker of the engine that dies takes its files' findings with it, so the run ends with the internal-error
    /// status instead of reporting fewer findings or clean.
    @Test func lintExitsWithAnInternalErrorWhenAnEngineWorkerIsKilled() async throws {
        // Arrange
        let fixture = Tooling.lintFixtures.appending(path: "L4/bad-print", directoryHint: .isDirectory)
        let root = try Tooling.copyToScratch(fixture)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

        // Act
        let result = try await Tooling.run(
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
    @Test func lintReadsEachFileOnceAndStartsTheSameToolsForTenAndThreeHundredFiles() async throws {
        // Arrange
        let small = try makeLargeRoot(files: 10)
        let large = try makeLargeRoot(files: 300)
        let standIns = try makeSwiftStandIn()
        let path = "\(standIns.path(percentEncoded: false)):\(ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")"

        // Act
        let smallRun = try await Tooling.run(
            Tooling.script("lint.sh"), arguments: ["--root", small.path(percentEncoded: false)], environment: ["PATH": path])
        let largeRun = try await Tooling.run(
            Tooling.script("lint.sh"), arguments: ["--root", large.path(percentEncoded: false)], environment: ["PATH": path])

        // Assert
        #expect(smallRun.status == 0)
        #expect(largeRun.status == 0)
        #expect(smallRun.standardOutput.isEmpty)
        #expect(smallRun.standardError.contains("lint: read 11 files once, started 7 tools\n"))
        #expect(largeRun.standardError.contains("lint: read 301 files once, started 7 tools\n"))
    }

    /// A fixture root copied into the test's scratch scope, with the lint options that hand in its checked-in
    /// SwiftPM output.
    private struct FixtureCopy {
        /// The copied root.
        let root: URL
        /// ``LintFixture/inputArguments(root:)`` of the copy.
        let inputs: [String]
    }

    /// One undocumented symbol of a target's symbol graph, as the compiler writes it.
    private struct GraphSymbol {
        /// The symbol kind, such as `swift.extension` or `swift.method`.
        let kind: String
        /// The path components, such as `["Array", "shout()"]`.
        let path: [String]
        /// The file name in the target's Sources folder.
        let file: String
        /// The zero-based line of the symbol's name.
        let line: Int
    }

    /// Copies a fixture root into the test's scratch scope and hands in its checked-in SwiftPM output.
    private func fixtureWithInputs(_ name: String) throws -> FixtureCopy {
        let root = try Tooling.copyToScratch(Tooling.lintFixtures.appending(path: name, directoryHint: .isDirectory))
        return FixtureCopy(root: root, inputs: try LintFixture.inputArguments(root: root))
    }

    /// The path of a folder as `scripts/lint.sh` names it (`pwd -P`): symbolic links resolved, no trailing slash.
    private func resolvedPath(_ folder: URL) -> String {
        var path = folder.resolvingSymlinksInPath().path(percentEncoded: false)
        if path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// A symbol graph of `target` (its own `<T>.symbols.json` or an extension graph `<T>@<Other>.symbols.json`)
    /// holding the given undocumented symbols, located in `Sources/<target>` of `root`.
    private func symbolGraph(root: URL, target: String, symbols graphSymbols: [GraphSymbol]) throws -> String {
        let symbols: [[String: Any]] = graphSymbols.map { symbol in
            [
                "kind": ["identifier": symbol.kind],
                "pathComponents": symbol.path,
                "location": [
                    "uri": "file://\(resolvedPath(root))/Sources/\(target)/\(symbol.file)",
                    "position": ["line": symbol.line, "character": 4],
                ],
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: ["symbols": symbols], options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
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
        // Arrange
        let fixture = try fixtureWithInputs("L1/good")
        try #"{"name":"Fixture","targets":[{"name":"FabricJSON","type":"regular","dependencies":[]}]}"#
            .write(to: fixture.root.appending(path: "package.json"), atomically: true, encoding: .utf8)

        // Act
        let result = try await lint(fixture.root, ["--rules", "L1"] + fixture.inputs)

        // Assert
        #expect(result.status == 70)
        #expect(result.standardOutput.isEmpty)
        #expect(result.standardError.contains("lint: internal error: Sources/FabricCore has no target in the package description\n"))
    }

    /// With `--changed`, L6 runs only when a Swift file under Sources differs from the base: a change to tests alone
    /// cannot add an undocumented symbol, and it no longer builds the package for the graphs. The `swift` stand-in
    /// fails and leaves a mark, so a build started anyway fails the run and shows.
    @Test func changedRunWithoutASourcesChangeBuildsNoGraphs() async throws {
        // Arrange
        let fixture = try fixtureWithInputs("L6/bad")
        let root = LintRoot(url: fixture.root)
        try await root.git(["init", "-q", "-b", "develop"])
        try await root.git(["add", "-A"])
        try await root.git(["commit", "-q", "-m", "base"])
        try root.write("Tests/LibTests/LibTests.swift", "/// A test file.\nlet probe = 1\n")
        let mark = try Tooling.makeScratchDirectory().appending(path: "swift-ran")
        let path = try swiftStandIn("touch '\(mark.path(percentEncoded: false))'\nexit 1")

        // Act
        let result = try await lint(fixture.root, ["--rules", "L6", "--changed", "--base", "develop"], environment: ["PATH": path])

        // Assert
        #expect(result.status == 0)
        #expect(result.standardOutput.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: mark.path(percentEncoded: false)))
    }

    /// With `--changed` and a Swift file of Sources changed, L6 reports what the full rule reports.
    @Test func changedRunWithASourcesChangeReportsWhatTheFullRunReports() async throws {
        // Arrange
        let fixture = try fixtureWithInputs("L6/bad")
        let root = LintRoot(url: fixture.root)
        try await root.git(["init", "-q", "-b", "develop"])
        try await root.git(["add", "-A"])
        try await root.git(["commit", "-q", "-m", "base"])
        let source = fixture.root.appending(path: "Sources/Lib/Lib.swift")
        try (try String(contentsOf: source, encoding: .utf8) + "// changed\n").write(to: source, atomically: true, encoding: .utf8)

        // Act
        let full = try await lint(fixture.root, ["--rules", "L6"] + fixture.inputs)
        let changed = try await lint(fixture.root, ["--rules", "L6", "--changed", "--base", "develop"] + fixture.inputs)

        // Assert
        #expect(full.status == 1)
        #expect(!full.standardOutput.isEmpty)
        #expect(changed.status == full.status)
        #expect(changed.standardOutput == full.standardOutput)
    }

    /// A Sources target without its symbol graph was not checked at all, so L6 refuses to call the run clean.
    @Test func lintFailsWhenASourcesTargetHasNoSymbolGraph() async throws {
        // Arrange
        let fixture = try fixtureWithInputs("L6/good")
        try FileManager.default.removeItem(at: fixture.root.appending(path: "symbolgraphs/Lib.symbols.json"))

        // Act
        let result = try await lint(fixture.root, ["--rules", "L6"] + fixture.inputs)

        // Assert
        #expect(result.status == 70)
        #expect(result.standardOutput.isEmpty)
        #expect(result.standardError.contains("lint: internal error: Sources/Lib has no symbol graph Lib.symbols.json in "))
    }

    /// Graphs whose locations do not lie under the checked root (here the checked-in `@ROOT@` placeholder left in
    /// place, as a changed location format would) would make every symbol look foreign and the run clean, so a
    /// target whose graphs hold no symbol in its own folder is an internal error.
    @Test func lintFailsWhenTheSymbolGraphsHoldNoSymbolInTheTargetsSources() async throws {
        // Arrange
        let root = try Tooling.copyToScratch(Tooling.lintFixtures.appending(path: "L6/bad", directoryHint: .isDirectory))
        let graphs = root.appending(path: "symbolgraphs", directoryHint: .isDirectory).path(percentEncoded: false)

        // Act
        let result = try await lint(root, ["--rules", "L6", "--symbol-graphs", graphs])

        // Assert
        #expect(result.status == 70)
        #expect(result.standardOutput.isEmpty)
        #expect(result.standardError.contains(
            "lint: internal error: the symbol graphs of Lib hold no symbol in Sources/Lib/; the location format may have changed\n"))
    }

    /// A graph folder that does not exist is a build that never ran, never a clean tree.
    @Test func lintFailsWhenTheSymbolGraphFolderDoesNotExist() async throws {
        // Arrange
        let fixture = try fixtureWithInputs("L6/good")
        let missing = fixture.root.appending(path: "no-graphs").path(percentEncoded: false)

        // Act
        let result = try await lint(fixture.root, ["--rules", "L6", "--symbol-graphs", missing])

        // Assert
        #expect(result.status == 70)
        #expect(result.standardOutput.isEmpty)
        #expect(result.standardError.contains("lint: internal error: the symbol graph folder \(missing) does not exist"))
    }

    /// The compiler never deletes `<T>@<Other>.symbols.json` once T stops extending Other's types, so a hit of an
    /// extension graph counts only while its file still declares the symbol at that line; current ones are reported,
    /// including an extension block whose source spells the type in sugar (`extension [String]` is `Array`).
    @Test func lintReportsCurrentExtensionGraphSymbolsAndIgnoresOneWhoseDeclarationIsGone() async throws {
        // Arrange
        let fixture = try fixtureWithInputs("L6/good")
        try "extension [String] {\n    func shout() -> [String] { map { $0.uppercased() } }\n}\n"
            .write(to: fixture.root.appending(path: "Sources/Lib/Shout.swift"), atomically: true, encoding: .utf8)
        let symbols = [
            GraphSymbol(kind: "swift.extension", path: ["Array"], file: "Shout.swift", line: 0),
            GraphSymbol(kind: "swift.method", path: ["Array", "shout()"], file: "Shout.swift", line: 1),
            GraphSymbol(kind: "swift.method", path: ["Array", "whisper()"], file: "Gone.swift", line: 1),
        ]
        try symbolGraph(root: fixture.root, target: "Lib", symbols: symbols)
            .write(to: fixture.root.appending(path: "symbolgraphs/Lib@Swift.symbols.json"), atomically: true, encoding: .utf8)

        // Act
        let result = try await lint(fixture.root, ["--rules", "L6"] + fixture.inputs)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardOutput == """
            L6 Sources/Lib/Shout.swift:1: Array has no doc comment
            L6 Sources/Lib/Shout.swift:2: Array.shout() has no doc comment

            """)
    }

    /// Without a graph folder, L6 runs the incremental debug build with the shared options (the cache, and no build
    /// folder of the caller's for a foreign root) and reads the graphs that build wrote into the root's
    /// `.build/symbolgraphs`.
    @Test func lintBuildsAndReadsTheGraphsOfTheBuildWhenNoGraphFolderIsGiven() async throws {
        // Arrange
        let fixture = try fixtureWithInputs("L6/bad")
        let log = try Tooling.makeScratchDirectory().appending(path: "swift.log").path(percentEncoded: false)
        let path = try swiftStandIn("""
            echo "$*" >> '\(log)'
            mkdir -p "$3/.build/symbolgraphs" && cp "$3/symbolgraphs/Lib.symbols.json" "$3/.build/symbolgraphs/"
            """)
        let cache = try Tooling.makeScratchDirectory().path(percentEncoded: false)
        let elsewhere = try Tooling.makeScratchDirectory().path(percentEncoded: false)

        // Act
        let result = try await lint(
            fixture.root, ["--rules", "L6"],
            environment: ["PATH": path, "FABRIC_SWIFTPM_CACHE": cache, "FABRIC_SCRATCH_PATH": elsewhere])
        let calls = try String(contentsOfFile: log, encoding: .utf8).split(separator: "\n").map(String.init)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardOutput == "L6 Sources/Lib/Lib.swift:5: Documented.y has no doc comment\n")
        #expect(calls.count == 1)
        #expect(calls.first?.hasPrefix("build --package-path \(resolvedPath(fixture.root)) --cache-path \(cache)") == true)
        #expect(calls.first?.contains("--scratch-path") == false)
    }

    /// A queue lint job checks the repository the script belongs to with `FABRIC_SCRATCH_PATH` set to the group's
    /// build, so L6's own build goes to that folder: built in the root's `.build` instead, every standalone lint would
    /// compile a second full debug build beside it.
    @Test func lintBuildsInTheScratchPathWhenItChecksItsOwnRepository() async throws {
        // Arrange
        let repository = try Tooling.copyToScratch(Tooling.lintFixtures.appending(path: "L6/bad", directoryHint: .isDirectory))
        _ = try LintFixture.inputArguments(root: repository)
        let scripts = repository.appending(path: "scripts", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scripts.appending(path: "lib"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Tooling.script("lint.sh"), to: scripts.appending(path: "lint.sh"))
        try FileManager.default.copyItem(at: Tooling.script("lint"), to: scripts.appending(path: "lint"))
        try FileManager.default.copyItem(
            at: Tooling.script("lib/swift-flags.sh"), to: scripts.appending(path: "lib/swift-flags.sh"))
        let log = try Tooling.makeScratchDirectory().appending(path: "swift.log").path(percentEncoded: false)
        let path = try swiftStandIn("""
            echo "$*" >> '\(log)'
            mkdir -p "$3/.build/symbolgraphs" && cp "$3/symbolgraphs/Lib.symbols.json" "$3/.build/symbolgraphs/"
            """)
        let cache = try Tooling.makeScratchDirectory().path(percentEncoded: false)
        let scratchPath = try Tooling.makeScratchDirectory().path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            scripts.appending(path: "lint.sh"), arguments: ["--rules", "L6"],
            environment: ["PATH": path, "FABRIC_SWIFTPM_CACHE": cache, "FABRIC_SCRATCH_PATH": scratchPath])
        let calls = try String(contentsOfFile: log, encoding: .utf8).split(separator: "\n").map(String.init)

        // Assert
        #expect(result.status == 1, "\(result.standardError)")
        #expect(result.standardOutput == "L6 Sources/Lib/Lib.swift:5: Documented.y has no doc comment\n")
        #expect(calls.count == 1)
        #expect(calls.first?.hasPrefix("build --package-path \(resolvedPath(repository)) --cache-path \(cache)") == true)
        #expect(calls.first?.hasSuffix(" --scratch-path \(scratchPath)") == true)
    }

    /// With no `FABRIC_SCRATCH_PATH` (the hand-in script's lint runs in a test-class job, which the limiter gives none),
    /// lint on its own repository builds in the repository's one build folder, `.build/b`, never in SwiftPM's default
    /// `.build`: 47 folders held such a second build of 2.2 GB each on 2026-11-17.
    @Test func lintBuildsInTheRepositorysBuildFolderWhenNoneIsNamed() async throws {
        // Arrange
        let repository = try Tooling.copyToScratch(Tooling.lintFixtures.appending(path: "L6/bad", directoryHint: .isDirectory))
        _ = try LintFixture.inputArguments(root: repository)
        let scripts = repository.appending(path: "scripts", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scripts.appending(path: "lib"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Tooling.script("lint.sh"), to: scripts.appending(path: "lint.sh"))
        try FileManager.default.copyItem(at: Tooling.script("lint"), to: scripts.appending(path: "lint"))
        try FileManager.default.copyItem(
            at: Tooling.script("lib/swift-flags.sh"), to: scripts.appending(path: "lib/swift-flags.sh"))
        let log = try Tooling.makeScratchDirectory().appending(path: "swift.log").path(percentEncoded: false)
        let path = try swiftStandIn("""
            echo "$*" >> '\(log)'
            mkdir -p "$3/.build/symbolgraphs" && cp "$3/symbolgraphs/Lib.symbols.json" "$3/.build/symbolgraphs/"
            """)
        let cache = try Tooling.makeScratchDirectory().path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            scripts.appending(path: "lint.sh"), arguments: ["--rules", "L6"],
            environment: ["PATH": path, "FABRIC_SWIFTPM_CACHE": cache, "FABRIC_SCRATCH_PATH": ""])
        let calls = try String(contentsOfFile: log, encoding: .utf8).split(separator: "\n").map(String.init)

        // Assert
        #expect(result.status == 1, "\(result.standardError)")
        #expect(calls.count == 1)
        #expect(calls.first?.hasSuffix(" --scratch-path \(resolvedPath(repository))/.build/b") == true, "\(calls)")
    }

    /// L6 shares the targets out among at most eight jq calls, every eighth target to one call, so with nine targets
    /// the first call reads the first and the ninth. Its findings follow the graph files' byte order whichever call
    /// read them: neither the calls' order (`Alpha`, `India`, `Bravo`, ...) nor any other shows through.
    @Test func lintPrintsTheFindingsOfNineTargetsInGraphOrderAcrossItsJqCalls() async throws {
        // Arrange
        let root = try Tooling.makeScratchDirectory().appending(path: "root", directoryHint: .isDirectory)
        let targets = ["Alpha", "Bravo", "Charlie", "Delta", "Echo", "Foxtrot", "Golf", "Hotel", "India"]
        let graphs = root.appending(path: "symbolgraphs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: graphs, withIntermediateDirectories: true)
        for target in targets {
            let folder = root.appending(path: "Sources/\(target)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try "struct \(target)Thing {}\n".write(
                to: folder.appending(path: "\(target).swift"), atomically: true, encoding: .utf8)
            let symbol = GraphSymbol(kind: "swift.struct", path: ["\(target)Thing"], file: "\(target).swift", line: 0)
            try symbolGraph(root: root, target: target, symbols: [symbol])
                .write(to: graphs.appending(path: "\(target).symbols.json"), atomically: true, encoding: .utf8)
        }

        // Act
        let result = try await lint(root, ["--rules", "L6", "--symbol-graphs", graphs.path(percentEncoded: false)])

        // Assert
        #expect(result.status == 1)
        #expect(result.standardOutput == targets.map { "L6 Sources/\($0)/\($0).swift:1: \($0)Thing has no doc comment\n" }.joined())
    }

    /// Graphs that lost the `location` key (renamed here, as a changed graph format would) place no symbol at all, so
    /// every symbol would drop out and the run would read clean; the guard counts every symbol a target's graphs
    /// hold, located or not, and fails the run.
    @Test func lintFailsWhenTheSymbolGraphsLostTheLocationKey() async throws {
        // Arrange
        let fixture = try fixtureWithInputs("L6/bad")
        let graph = fixture.root.appending(path: "symbolgraphs/Lib.symbols.json")
        let text = try String(contentsOf: graph, encoding: .utf8)
        try text.replacingOccurrences(of: "\"location\"", with: "\"loc\"").write(to: graph, atomically: true, encoding: .utf8)

        // Act
        let result = try await lint(fixture.root, ["--rules", "L6"] + fixture.inputs)

        // Assert
        #expect(result.status == 70)
        #expect(result.standardOutput.isEmpty)
        #expect(result.standardError.contains(
            "lint: internal error: the symbol graphs of Lib hold no symbol in Sources/Lib/; the location format may have changed\n"))
    }

    /// swift-format checks the files on every core and prints them in whatever order they finish, so L10 puts its
    /// lines in path, line and column order (numbers as numbers), and it runs with the pretty-printer off.
    @Test func lintPrintsSwiftFormatFindingsInPathLineAndColumnOrder() async throws {
        // Arrange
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

        // Act
        let result = try await lint(root, ["--rules", "L10"], environment: ["PATH": path])
        let calls = try String(contentsOfFile: log, encoding: .utf8)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardOutput == [
            "A.swift:9:7", "A.swift:9:12", "A.swift:10:3", "B.swift:2:1",
        ].map { "L10 Sources/FabricCore/\($0): error: [NeverForceUnwrap] do not force unwrap\n" }.joined())
        #expect(calls.hasPrefix("format lint --strict --parallel --debug-disable-pretty-print --configuration "))
    }
}
