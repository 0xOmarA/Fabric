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

    /// The name shown in the test report.
    var testDescription: String { "\(tool) under \(rule)" }

    /// The tools whose failure used to read as "nothing found".
    static let all: [BrokenTool] = [
        BrokenTool(tool: "grep", rule: "L4", fixture: "L4/bad-print"),
        BrokenTool(tool: "sed", rule: "L4", fixture: "L4/bad-print"),
        BrokenTool(tool: "awk", rule: "L9", fixture: "L9/bad-extra-comment"),
        BrokenTool(tool: "find", rule: "L2", fixture: "L2/bad"),
    ]
}

/// `scripts/lint.sh` must never turn trouble in its own tooling into a clean result, and must not leak
/// descriptors however many files it scans.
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

    /// Builds a root with `count` documented Swift files and one forbidden `print` in the middle one.
    private func makeLargeRoot(files count: Int) throws -> URL {
        let scratch = try Tooling.makeScratchDirectory()
        let root = scratch.appending(path: "root", directoryHint: .isDirectory)
        let sources = root.appending(path: "Sources/FabricCore", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        try (0..<count).forEach { index in
            let name = "File\(index)"
            let body =
                index == count / 2
                ? "/// Prints.\nfunc \(name)() { print(\"x\") }\n"
                : "/// Nothing.\nstruct \(name) {}\n"
            try body.write(to: sources.appending(path: "\(name).swift"), atomically: true, encoding: .utf8)
        }
        return root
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
            Tooling.script("lint.sh"), arguments: ["--root", root.path(), "--rules", broken.rule],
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

    /// With a small descriptor limit the shell-only rules still scan every file and find the one violation, which
    /// holds only while no loop leaves a descriptor open per file.
    @Test func lintFindsTheViolationAmongOneHundredFilesUnderADescriptorLimitOf32() throws {
        // Arrange
        let root = try makeLargeRoot(files: 100)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

        // Act
        let result = try runLimited(limit: 32, root: root, rules: "L2,L3,L4,L5,L7,L8,L9,L11,L12,L13,L14")

        // Assert
        #expect(
            result.standardOutput
                == "L4 Sources/FabricCore/File50.swift:2: forbidden logging call, use os.Logger through Log (BB 7)\n"
        )
        #expect(result.status == 1)
        #expect(result.standardError.contains("lint: 1 finding(s)"))
    }
}
