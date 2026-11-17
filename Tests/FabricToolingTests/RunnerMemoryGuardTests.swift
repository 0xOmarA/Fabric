import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test-target.sh` passes a cancel of its job on to the test process (`scripts/lib/stall-stop.py`), and ends a
/// test process whose memory footprint passes `FABRIC_TEST_MEMORY_LIMIT_GB` and fails
/// its bundle naming the test that ran and the footprint (`scripts/lib/stall-stop.py`); a test that stays below the
/// limit is left alone. On 2026-11-17 a deliberate-mistake run grew one test process to 51 GB on this 48 GB Mac in two
/// and a half minutes, which the stall bound (300 s without a test ending) did not stop.
///
/// The planted test dirties one byte of every page it allocates, so most of its memory is pages of zeros the system
/// compresses: the footprint counts them, a resident-size reading would not. It stops by itself at 2 GB, so a guard
/// that failed fails this test instead of filling the Mac. The planted tests are a package of their own in the test's
/// scratch folder with copies of the script and its checkers, built and run there (as ``RunnerEndedTests``).
@Suite(.scratchDirectory)
struct RunnerMemoryGuardTests {
    /// The planted package's manifest.
    static let manifest = """
        // swift-tools-version: 6.0
        import PackageDescription

        let package = Package(
            name: "PlantedMemory", platforms: [.macOS(.v15)],
            targets: [.testTarget(name: "GrowingTests", path: "Tests/GrowingTests")])

        """

    /// One test that grows until it is ended (or reaches 2 GB), one that holds 64 MB and passes, one that waits to be
    /// ended and records the TERM it gets.
    static let tests = """
        import Foundation
        import Testing

        /// Allocates 32 MB at a time and dirties one byte of each page, keeping everything.
        func grow(upTo bytes: Int) -> Int {
            var kept: [[UInt8]] = []
            let chunk = 32 << 20
            while kept.count * chunk < bytes {
                var block = [UInt8](repeating: 0, count: chunk)
                for page in stride(from: 0, to: chunk, by: 4096) {
                    block[page] = 1
                }
                kept.append(block)
                usleep(10_000)
            }
            return kept.count
        }

        @Test func allocatesUntilEnded() {
            #expect(grow(upTo: 2 << 30) > 0)
        }

        @Test func holdsALittle() {
            #expect(grow(upTo: 64 << 20) == 2)
        }

        /// Writes its process id, then waits up to 60 s to be ended; on TERM it leaves a marker and exits.
        @Test func waitsToBeEnded() throws {
            let folder = try #require(ProcessInfo.processInfo.environment["PLANTED_MARKERS"])
            signal(SIGTERM, SIG_IGN)
            let terminated = DispatchSource.makeSignalSource(signal: SIGTERM)
            terminated.setEventHandler {
                FileManager.default.createFile(atPath: folder + "/signalled", contents: nil)
                exit(143)
            }
            terminated.resume()
            try "\\(getpid())".write(toFile: folder + "/pid", atomically: true, encoding: .utf8)
            FileHandle.standardError.write(Data("PLANTED READY\\n".utf8))
            for _ in 0..<600 {
                usleep(100_000)
            }
        }

        """

    /// The growing test is ended by the guard and named with the footprint; the small one passes under the same limit.
    @Test func aTestProcessPastTheMemoryLimitIsEndedAndNamed() async throws {
        // Arrange
        let root = try Self.plantedPackage()
        let script = root.appending(path: "scripts/test-target.sh").path(percentEncoded: false)
        let scratch = root.appending(path: ".build", directoryHint: .isDirectory).path(percentEncoded: false)
        func run(_ filter: String) async throws -> (status: Int32, output: String) {
            let result = try await Tooling.run(
                URL(filePath: "/bin/bash"), arguments: [script, "GrowingTests", "--scratch-path", scratch, "--", "--filter", filter],
                environment: ["FABRIC_TEST_MEMORY_LIMIT_GB": "0.5"], currentDirectory: root)
            return (result.status, result.standardOutput + result.standardError)
        }

        // Act
        let growing = try await run("allocatesUntilEnded")
        let small = try await run("holdsALittle")

        // Assert
        #expect(growing.status == 1, "\(growing.output)")
        #expect(growing.output.contains("test-target.sh: GrowingTests: test process ended by the memory guard at "), "\(growing.output)")
        #expect(growing.output.contains("allocatesUntilEnded()") && growing.output.contains(" GB (resident "), "\(growing.output)")
        #expect(growing.output.contains("test-target.sh: failed: GrowingTests"), "\(growing.output)")
        #expect(small.status == 0, "\(small.output)")
        #expect(!small.output.contains("memory guard"), "\(small.output)")
    }

    /// Starts the script as the limiter starts a job, in a session of its own, sends that session TERM once the
    /// planted test says it is waiting, and reads the output to its end: the stopper holds it until the test process
    /// it started has ended, so the end of the output is the end of the cancel. Prints whether the test said so.
    static let cancelDriver = """
        import os, signal, subprocess, sys
        job = subprocess.Popen(["/bin/bash"] + sys.argv[1:], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
        ready = False
        for line in job.stdout:
            if not ready and b"PLANTED READY" in line:
                ready = True
                os.killpg(job.pid, signal.SIGTERM)
        job.wait()
        print("ready" if ready else "never ready")

        """

    /// A cancel of the job signals the job's process group, which holds the script and its stopper but not the test
    /// process (a session of its own): the stopper passes the TERM on, so the test process is signalled and ends.
    @Test func aCancelOfTheJobEndsTheTestProcess() async throws {
        // Arrange
        let root = try Self.plantedPackage()
        let markers = try Tooling.makeScratchDirectory()
        let script = root.appending(path: "scripts/test-target.sh").path(percentEncoded: false)
        let scratch = root.appending(path: ".build", directoryHint: .isDirectory).path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"),
            arguments: ["-I", "-c", Self.cancelDriver, script, "GrowingTests", "--scratch-path", scratch, "--", "--filter", "waitsToBeEnded"],
            environment: ["PLANTED_MARKERS": markers.path(percentEncoded: false)], currentDirectory: root)
        let pidFile = markers.appending(path: "pid").path(percentEncoded: false)
        let testProcess = Int32((try? String(contentsOfFile: pidFile, encoding: .utf8)) ?? "") ?? 0

        // Assert
        #expect(result.standardOutput.contains("ready") && !result.standardOutput.contains("never ready"), "\(result.standardOutput)")
        #expect(FileManager.default.fileExists(atPath: markers.appending(path: "signalled").path(percentEncoded: false)), "the test process was not signalled")
        #expect(testProcess > 0 && kill(testProcess, 0) != 0, "the test process \(testProcess) outlived the cancel")
    }

    /// A folder holding the planted package and copies of the runner script and its checkers, in the test's scratch scope.
    static func plantedPackage() throws -> URL {
        let root = try Tooling.makeScratchDirectory().appending(path: "planted-memory", directoryHint: .isDirectory)
        let files = FileManager.default
        try files.createDirectory(at: root.appending(path: "scripts/lib", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try files.createDirectory(at: root.appending(path: "Tests/GrowingTests", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try files.copyItem(at: Tooling.script("test-target.sh"), to: root.appending(path: "scripts/test-target.sh"))
        try files.copyItem(at: Tooling.script("lib/run-ended.py"), to: root.appending(path: "scripts/lib/run-ended.py"))
        try files.copyItem(at: Tooling.script("lib/stall-stop.py"), to: root.appending(path: "scripts/lib/stall-stop.py"))
        try manifest.write(to: root.appending(path: "Package.swift"), atomically: true, encoding: .utf8)
        try tests.write(to: root.appending(path: "Tests/GrowingTests/Growing.swift"), atomically: true, encoding: .utf8)
        return root
    }
}
