import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/lint.sh` run on its own keeps every temporary file inside the repository it belongs to: its scratch
/// folder and the `TMPDIR` of every tool it starts (SwiftPM writes `TemporaryDirectory.*` folders and lock files
/// there on each `swift package` call) live in a folder of the run under `.build/lint-tmp`, deleted when the run
/// ends, and the folder of a killed run goes at the next run's start. Each run here gets an empty
/// `FABRIC_LINT_TMP_ROOT`, so it keeps the default folder that `Tooling.run` otherwise moves into the test's scope.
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
    @Test func lintGivesSwiftATemporaryFolderOfItsRunInsideTheRepositoryAndDeletesIt() async throws {
        // Arrange
        let copy = try makeLintCopy()
        let root = try Tooling.copyToScratch(Tooling.lintFixtures.appending(path: "L1/good", directoryHint: .isDirectory))
        let callerTemporaryFolder = try Tooling.makeScratchDirectory()
        let log = try Tooling.makeScratchDirectory().appending(path: "swift-tmpdir.log")
        let standIns = try makeSwiftStandIn(log: log)
        let path = "\(standIns.path(percentEncoded: false)):\(ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")"

        // Act
        let result = try await Tooling.run(
            copy.script, arguments: ["--root", root.path(percentEncoded: false), "--rules", "L1"],
            environment: ["PATH": path, "TMPDIR": callerTemporaryFolder.path(percentEncoded: false), "FABRIC_LINT_TMP_ROOT": ""])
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

    /// A run keeps its run.lock until the rest of its folder is gone, so a concurrent run's sweep at any step of the
    /// deletion leaves the folder alone until only the lock is left, and a sweep that then takes the folder first
    /// does not change the run's exit status. The fixture rule L92 sweeps lint-tmp, as a starting run does, after
    /// every entry the engine removes and logs whether the folder survived (the former deletion removed run.lock
    /// early and died when a sweep took the folder under it, so lint exited 2).
    @Test func lintKeepsItsRunLockUntilTheRestOfItsFolderIsGoneAndEndsWithItsOwnStatus() async throws {
        // Arrange
        let copy = try makeLintCopy()
        let root = try LintRoot.make()
        try root.write("Sources/FabricCore/Plain.swift", "/// Nothing.\nstruct Plain {}\n")
        let log = try Tooling.makeScratchDirectory().appending(path: "sweeps.log")
        let fixtureRules = Tooling.lintFixtures.deletingLastPathComponent()
            .appending(path: "lint-engine/rules", directoryHint: .isDirectory)

        // Act
        let result = try await Tooling.run(
            copy.script,
            arguments: [
                "--root", root.url.path(percentEncoded: false), "--rules", "L92",
                "--rule-dir", fixtureRules.path(percentEncoded: false),
            ],
            environment: ["LINT_FIXTURE_SWEEP_LOG": log.path(percentEncoded: false), "FABRIC_LINT_TMP_ROOT": ""])
        let sweeps = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
        let leftInLintTmp = try FileManager.default.contentsOfDirectory(atPath: copy.lintTmp.path(percentEncoded: false))

        // Assert
        #expect(result.status == 1)
        #expect(result.standardOutput == "L92 Sources/FabricCore/Plain.swift:1: fixture finding\n")
        #expect(!result.standardError.contains("cannot delete"))
        #expect(sweeps.count > 1)
        #expect(sweeps.last == "run.lock gone")
        #expect(sweeps.dropLast().allSatisfy { $0.hasSuffix(" kept") && !$0.hasPrefix("run.lock") })
        #expect(leftInLintTmp == [".runs.lock"])
    }

    /// A lint run killed with `SIGKILL` leaves its folder behind; the next run deletes it, and a half-made folder
    /// without a lock, but keeps a folder whose run lock a live process holds (a tool the killed run started)
    /// until that process is gone.
    @Test func lintDeletesTheFolderOfAKilledRunAndKeepsOneWhoseLockIsHeld() async throws {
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
        let holder = try await FlockHolder.start(holding: live.appending(path: "run.lock"))
        let arguments = ["--root", root.path(percentEncoded: false), "--rules", "L2"]

        // Act
        let whileAlive = try await Tooling.run(copy.script, arguments: arguments, environment: ["FABRIC_LINT_TMP_ROOT": ""])
        let leftWhileAlive = try FileManager.default.contentsOfDirectory(atPath: copy.lintTmp.path(percentEncoded: false)).sorted()
        try await holder.finish()
        let afterwards = try await Tooling.run(copy.script, arguments: arguments, environment: ["FABRIC_LINT_TMP_ROOT": ""])
        let leftAfterwards = try FileManager.default.contentsOfDirectory(atPath: copy.lintTmp.path(percentEncoded: false)).sorted()

        // Assert
        #expect(whileAlive.status == 0)
        #expect(leftWhileAlive == [".runs.lock", "run-live"])
        #expect(afterwards.status == 0)
        #expect(leftAfterwards == [".runs.lock"])
    }

    /// `FABRIC_LINT_TMP_ROOT` moves the run folders out of `.build/lint-tmp`: the run sweeps a killed run's folder
    /// there, makes and deletes its own there, and never creates the default folder.
    @Test func lintKeepsItsRunFoldersInTheFolderTheEnvironmentNames() async throws {
        // Arrange
        let copy = try makeLintCopy()
        let root = try Tooling.copyToScratch(Tooling.lintFixtures.appending(path: "L2/good", directoryHint: .isDirectory))
        let named = try Tooling.makeScratchDirectory().appending(path: "lint-runs", directoryHint: .isDirectory)
        let killed = named.appending(path: "run-killed", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: killed, withIntermediateDirectories: true)
        try Data().write(to: killed.appending(path: "run.lock"))

        // Act
        let result = try await Tooling.run(
            copy.script, arguments: ["--root", root.path(percentEncoded: false), "--rules", "L2"],
            environment: ["FABRIC_LINT_TMP_ROOT": named.path(percentEncoded: false)])
        let left = try FileManager.default.contentsOfDirectory(atPath: named.path(percentEncoded: false)).sorted()

        // Assert
        #expect(result.status == 0)
        #expect(left == [".runs.lock"])
        #expect(!FileManager.default.fileExists(atPath: copy.lintTmp.path(percentEncoded: false)))
    }
}
