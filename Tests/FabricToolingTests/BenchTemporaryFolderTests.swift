import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/bench.sh` run on its own (`--record`, the compare gate) keeps every temporary file inside the
/// repository it belongs to: its work folder and the `TMPDIR` of every tool it starts (`swift build` of FabricBench
/// writes `TemporaryDirectory.*` folders and lock files there) live in a folder of the run under
/// `.build/bench-tmp`, deleted when the run ends, and the folder of a killed run goes at the next run's start.
@Suite(.scratchDirectory)
struct BenchTemporaryFolderTests {
    /// A throwaway repository holding a copy of the bench script, so its `.build/bench-tmp` is the test's own.
    private struct BenchCopy {
        /// The copied repository's root.
        let repository: URL
        /// The copied script.
        let script: URL
        /// `.build/bench-tmp` of the copied repository.
        var benchTmp: URL { repository.appending(path: ".build/bench-tmp", directoryHint: .isDirectory) }
    }

    /// Copies `scripts/bench.sh` into a fresh repository folder of the test's scratch scope.
    private func makeBenchCopy() throws -> BenchCopy {
        let repository = try Tooling.makeScratchDirectory().appending(path: "repository", directoryHint: .isDirectory)
        let scripts = repository.appending(path: "scripts", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        let script = scripts.appending(path: "bench.sh")
        try FileManager.default.copyItem(at: Tooling.script("bench.sh"), to: script)
        return BenchCopy(repository: repository, script: script)
    }

    /// A `PATH` folder whose `swift` behaves like SwiftPM towards `TMPDIR` (it leaves a `TemporaryDirectory.*`
    /// folder and a lock file there), records the `TMPDIR` it saw in `log` and fails, which bench reports as a
    /// failed build.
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

    /// The `swift build` of `bench.sh --record` sees a `TMPDIR` inside the run's folder under `.build/bench-tmp`,
    /// never the caller's, and that folder, with what SwiftPM left in it, is gone once the run ended.
    @Test func benchGivesSwiftATemporaryFolderOfItsRunInsideTheRepositoryAndDeletesIt() throws {
        // Arrange
        let copy = try makeBenchCopy()
        let callerTemporaryFolder = try Tooling.makeScratchDirectory()
        let log = try Tooling.makeScratchDirectory().appending(path: "swift-tmpdir.log")
        let standIns = try makeSwiftStandIn(log: log)
        let path = "\(standIns.path(percentEncoded: false)):\(ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")"

        // Act
        let result = try Tooling.run(
            copy.script, arguments: ["--record", "--scenario", "store.fence", "--runs", "1"],
            environment: [
                "PATH": path, "TMPDIR": callerTemporaryFolder.path(percentEncoded: false), "FABRIC_BENCH_HOST": "test-host",
            ])
        let seen = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
        let leftWithCaller = try FileManager.default.contentsOfDirectory(atPath: callerTemporaryFolder.path(percentEncoded: false))
        let leftInBenchTmp = try FileManager.default.contentsOfDirectory(atPath: copy.benchTmp.path(percentEncoded: false))

        // Assert
        #expect(result.status == 70)
        #expect(result.standardError.contains("swift build of FabricBench failed"))
        #expect(seen.count == 1)
        let seenFolder = try #require(seen.first)
        #expect(seenFolder.hasPrefix(copy.benchTmp.path(percentEncoded: false) + "run-"))
        #expect(URL(filePath: seenFolder).lastPathComponent == "tmp")
        #expect(!FileManager.default.fileExists(atPath: seenFolder))
        #expect(leftWithCaller.isEmpty)
        #expect(leftInBenchTmp == [".runs.lock"])
    }

    /// A bench run killed with `SIGKILL` leaves its folder behind; the next run deletes it, and a half-made
    /// folder without a lock, but keeps a folder whose run lock a live process holds (a FabricBench run the killed
    /// script started) until that process is gone.
    @Test func benchDeletesTheFolderOfAKilledRunAndKeepsOneWhoseLockIsHeld() throws {
        // Arrange
        let copy = try makeBenchCopy()
        let reports = try Tooling.makeScratchDirectory()
        let report = """
            {"formatVersion": 2, "scenario": "store.fence", "runs": 20, "gateClass": "gating", \
            "medianNanoseconds": 1000, "p95Nanoseconds": 1000, "p99Nanoseconds": 1000}
            """
        try report.write(to: reports.appending(path: "store.fence.1.json"), atomically: true, encoding: .utf8)
        let baseline = try Tooling.makeScratchDirectory().appending(path: "baseline.json")
        try #"{"formatVersion": 1, "host": "test-host", "scenarios": {"store.fence": {"medianNanoseconds": 1000}}}"#
            .write(to: baseline, atomically: true, encoding: .utf8)
        let killed = copy.benchTmp.appending(path: "run-killed", directoryHint: .isDirectory)
        let live = copy.benchTmp.appending(path: "run-live", directoryHint: .isDirectory)
        let halfMade = copy.benchTmp.appending(path: "run-halfmade", directoryHint: .isDirectory)
        for folder in [killed, live, halfMade] {
            try FileManager.default.createDirectory(
                at: folder.appending(path: "tmp/TemporaryDirectory.abc"), withIntermediateDirectories: true)
        }
        try Data().write(to: killed.appending(path: "run.lock"))
        try Data().write(to: live.appending(path: "run.lock"))
        let holder = try FlockHolder.start(holding: live.appending(path: "run.lock"))
        let arguments = [
            "--compare", "--measurements", reports.path(percentEncoded: false), "--baseline", baseline.path(percentEncoded: false),
        ]

        // Act
        let whileAlive = try Tooling.run(copy.script, arguments: arguments)
        let leftWhileAlive = try FileManager.default.contentsOfDirectory(atPath: copy.benchTmp.path(percentEncoded: false)).sorted()
        try holder.finish()
        let afterwards = try Tooling.run(copy.script, arguments: arguments)
        let leftAfterwards = try FileManager.default.contentsOfDirectory(atPath: copy.benchTmp.path(percentEncoded: false)).sorted()

        // Assert
        #expect(whileAlive.status == 0)
        #expect(whileAlive.standardOutput.contains("store.fence\tbaseline 1000 ns\tmeasured 1000 ns\t0%\tok"))
        #expect(leftWhileAlive == [".runs.lock", "run-live"])
        #expect(afterwards.status == 0)
        #expect(leftAfterwards == [".runs.lock"])
    }
}
