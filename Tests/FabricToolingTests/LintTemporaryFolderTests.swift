import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/lint.sh` run on its own keeps every temporary file inside the repository it belongs to: its scratch
/// folder and the `TMPDIR` of every tool it starts (SwiftPM writes `TemporaryDirectory.*` folders and lock files
/// there on each `swift package` call) live in a folder of the run under `.build/lint-tmp`, deleted when the run
/// ends, and the folder of a killed run goes at the next run's start.
@Suite(.scratchDirectory)
struct LintTemporaryFolderTests {
    /// A throwaway repository holding a copy of the lint script and its engine, so its `.build/lint-tmp` is the
    /// test's own.
    private struct LintCopy {
        /// The copied repository's root.
        let repository: URL
        /// The copied script.
        let script: URL
        /// `.build/lint-tmp` of the copied repository.
        var lintTmp: URL { repository.appending(path: ".build/lint-tmp", directoryHint: .isDirectory) }
    }

    /// Copies `scripts/lint.sh` and its engine (`scripts/lint/`) into a fresh repository folder of the test's
    /// scratch scope.
    private func makeLintCopy() throws -> LintCopy {
        let repository = try Tooling.makeScratchDirectory().appending(path: "repository", directoryHint: .isDirectory)
        let scripts = repository.appending(path: "scripts", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        let script = scripts.appending(path: "lint.sh")
        try FileManager.default.copyItem(at: Tooling.script("lint.sh"), to: script)
        try FileManager.default.copyItem(at: Tooling.script("lint"), to: scripts.appending(path: "lint"))
        return LintCopy(repository: repository, script: script)
    }

    /// A `PATH` folder whose `swift` behaves like SwiftPM towards `TMPDIR` (it leaves a `TemporaryDirectory.*`
    /// folder and a lock file there), records the `TMPDIR` it saw in `log` and fails, which lint reports as an internal error.
    private func makeSwiftStandIn(log: URL) throws -> URL {
        let folder = try Tooling.makeScratchDirectory()
        let stand = folder.appending(path: "swift")
        let program = """
            #!/bin/sh
            printf '%s\\n' "$TMPDIR" >> '\(log.path(percentEncoded: false))'
            mkdir -p "$TMPDIR/TemporaryDirectory.stand" && : > "$TMPDIR/_package_.swiftpm.lock"
            exit 1

            """
        try program.write(to: stand, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stand.path())
        return folder
    }

    /// The `swift package` call of L1 sees a `TMPDIR` inside the run's folder under `.build/lint-tmp`, never the
    /// caller's, and that folder, with what SwiftPM left in it, is gone once the run ended.
    @Test func lintGivesSwiftATemporaryFolderOfItsRunInsideTheRepositoryAndDeletesIt() throws {
        // Arrange
        let copy = try makeLintCopy()
        let root = try Tooling.copyToScratch(Tooling.lintFixtures.appending(path: "L1/good", directoryHint: .isDirectory))
        let callerTemporaryFolder = try Tooling.makeScratchDirectory()
        let log = try Tooling.makeScratchDirectory().appending(path: "swift-tmpdir.log")
        let standIns = try makeSwiftStandIn(log: log)
        let path = "\(standIns.path(percentEncoded: false)):\(ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")"

        // Act
        let result = try Tooling.run(
            copy.script, arguments: ["--root", root.path(percentEncoded: false), "--rules", "L1"],
            environment: ["PATH": path, "TMPDIR": callerTemporaryFolder.path(percentEncoded: false)])
        let seen = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
        let leftWithCaller = try FileManager.default.contentsOfDirectory(atPath: callerTemporaryFolder.path(percentEncoded: false))
        let leftInLintTmp = try FileManager.default.contentsOfDirectory(atPath: copy.lintTmp.path(percentEncoded: false))

        // Assert
        #expect(result.status == 70)
        #expect(result.standardOutput.contains("L1 Package.swift:1: swift package dump-package failed"))
        #expect(seen.count == 1)
        let seenFolder = try #require(seen.first)
        #expect(seenFolder.hasPrefix(copy.lintTmp.path(percentEncoded: false) + "run-"))
        #expect(URL(filePath: seenFolder).lastPathComponent == "tmp")
        #expect(!FileManager.default.fileExists(atPath: seenFolder))
        #expect(leftWithCaller.isEmpty)
        #expect(leftInLintTmp == [".runs.lock"])
    }

    /// A lint run killed with `SIGKILL` leaves its folder behind; the next run deletes it, and a half-made folder
    /// without a lock, but keeps a folder whose run lock a live process holds (a tool the killed run started)
    /// until that process is gone.
    @Test func lintDeletesTheFolderOfAKilledRunAndKeepsOneWhoseLockIsHeld() throws {
        // Arrange
        let copy = try makeLintCopy()
        let root = try Tooling.copyToScratch(Tooling.lintFixtures.appending(path: "L2/good", directoryHint: .isDirectory))
        let killed = copy.lintTmp.appending(path: "run-killed", directoryHint: .isDirectory)
        let live = copy.lintTmp.appending(path: "run-live", directoryHint: .isDirectory)
        let halfMade = copy.lintTmp.appending(path: "run-halfmade", directoryHint: .isDirectory)
        for folder in [killed, live, halfMade] {
            try FileManager.default.createDirectory(
                at: folder.appending(path: "tmp/TemporaryDirectory.abc"), withIntermediateDirectories: true)
        }
        try Data().write(to: killed.appending(path: "run.lock"))
        try Data().write(to: live.appending(path: "run.lock"))
        let holder = try FlockHolder.start(holding: live.appending(path: "run.lock"))
        let arguments = ["--root", root.path(percentEncoded: false), "--rules", "L2"]

        // Act
        let whileAlive = try Tooling.run(copy.script, arguments: arguments)
        let leftWhileAlive = try FileManager.default.contentsOfDirectory(atPath: copy.lintTmp.path(percentEncoded: false)).sorted()
        try holder.finish()
        let afterwards = try Tooling.run(copy.script, arguments: arguments)
        let leftAfterwards = try FileManager.default.contentsOfDirectory(atPath: copy.lintTmp.path(percentEncoded: false)).sorted()

        // Assert
        #expect(whileAlive.status == 0)
        #expect(leftWhileAlive == [".runs.lock", "run-live"])
        #expect(afterwards.status == 0)
        #expect(leftAfterwards == [".runs.lock"])
    }
}
