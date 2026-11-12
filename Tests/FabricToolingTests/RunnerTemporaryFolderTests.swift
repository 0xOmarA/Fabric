import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test.sh` keeps every temporary file of a run inside the repository: lint, `swift build`, `swift test`
/// and the bench get `TMPDIR` and the scratch facility's root (`FABRIC_TEST_SCRATCH_ROOT`) in a folder of the run
/// under `.build/test-tmp`, which the run deletes when it ends, and a folder whose run was killed goes at the next
/// run's start.
@Suite(.scratchDirectory)
struct RunnerTemporaryFolderTests {
    /// Every tool the run starts (in `all`: lint without L6, the build, the bin-path query, lint's L6 on the build's
    /// symbol graphs and the nine `swift test` calls)
    /// sees the same existing run folder inside the throwaway repository and inherits the run folder's lock, and the
    /// folder is gone once the run ended. The selection arguments of each `swift test` call are exactly the ones
    /// `--print-calls` prints for the run, so the selection tests that read the printed calls read what runs.
    @Test func runnerGivesEveryToolATemporaryFolderOfItsRunInsideTheRepositoryAndDeletesIt() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        let testTmp = Self.testTmp(of: repository)
        let printed = try await RunnerCalls.printed("all", runner: repository.runner, environment: repository.environment)

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["all"], environment: repository.environment)
        let calls = try repository.lines(of: repository.environmentLog).map { $0.split(separator: "\t").map(String.init) }
        let left = (try? FileManager.default.contentsOfDirectory(atPath: testTmp.path(percentEncoded: false))) ?? []
        let selections = try repository.lines(of: repository.swiftLog).filter { $0.hasPrefix("test ") }.map { line in
            let words = line.split(separator: " ").map(String.init)
            return Array(words.drop { $0 != "--xunit-output" }.dropFirst(2))
        }

        // Assert
        #expect(result.status == 0)
        #expect(calls.map { $0.first ?? "" } == ["lint", "swift", "swift", "lint"] + Array(repeating: "swift", count: 9))
        #expect(calls.allSatisfy { $0.count == 5 && $0[3] == "present" && $0[4] == "inherited" })
        let runFolders = Set(calls.compactMap { $0.count == 5 ? URL(filePath: $0[1]).deletingLastPathComponent().path() : nil })
        #expect(runFolders.count == 1)
        let runFolder = try #require(runFolders.first)
        #expect(runFolder.hasPrefix(testTmp.path(percentEncoded: false) + "run-"))
        #expect(calls.allSatisfy { $0.count == 5 && $0[1] == runFolder + "tmp" && $0[2] == runFolder + "test-scratch" })
        #expect(left == [".runs.lock"])
        #expect(selections == printed.map(\.arguments))
        #expect(printed.count == 9)
    }

    /// A runner killed with `SIGKILL` leaves its tools running with their temporary files in its folder, so the
    /// next run keeps a run folder while a live process holds its run lock (a `swift test` that inherited it) or
    /// the lock of a test process folder inside it, and deletes it once they are gone. A folder whose locks are
    /// free goes even when its name holds the pid of a live process (pids are reused).
    @Test func runnerKeepsTheFolderOfAKilledRunWhileItsProcessesLiveAndDeletesItAfterwards() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        let testTmp = Self.testTmp(of: repository)
        let orphanedTool = testTmp.appending(path: "run-orphaned", directoryHint: .isDirectory)
        let orphanedTest = testTmp.appending(path: "run-testing", directoryHint: .isDirectory)
        let abandoned = testTmp.appending(path: "run-abandoned", directoryHint: .isDirectory)
        let reusedPid = testTmp.appending(path: "run-\(getpid())", directoryHint: .isDirectory)
        for folder in [orphanedTool, orphanedTest, abandoned, reusedPid] {
            try FileManager.default.createDirectory(at: folder.appending(path: "tmp/TemporaryDirectory.abc"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: folder.appending(path: "test-scratch"), withIntermediateDirectories: true)
            try Data().write(to: folder.appending(path: "run.lock"))
        }
        let testLock = orphanedTest.appending(path: "test-scratch/4242-0000beef.lock")
        try Data().write(to: testLock)
        let toolHolder = try await FlockHolder.start(holding: orphanedTool.appending(path: "run.lock"))
        let testHolder = try await FlockHolder.start(holding: testLock)

        // Act
        let whileAlive = try await Tooling.run(repository.runner, arguments: ["unit"], environment: repository.environment)
        let leftWhileAlive = try FileManager.default.contentsOfDirectory(atPath: testTmp.path(percentEncoded: false)).sorted()
        let keptFiles = (try? FileManager.default.contentsOfDirectory(atPath: orphanedTool.appending(path: "tmp").path(percentEncoded: false))) ?? []
        try await toolHolder.finish()
        try await testHolder.finish()
        let afterwards = try await Tooling.run(repository.runner, arguments: ["unit"], environment: repository.environment)
        let leftAfterwards = try FileManager.default.contentsOfDirectory(atPath: testTmp.path(percentEncoded: false)).sorted()

        // Assert
        #expect(whileAlive.status == 0)
        #expect(leftWhileAlive.filter { $0.hasPrefix("run-") } == ["run-orphaned", "run-testing"])
        #expect(keptFiles == ["TemporaryDirectory.abc"])
        #expect(afterwards.status == 0)
        #expect(leftAfterwards.filter { $0.hasPrefix("run-") }.isEmpty)
    }

    /// A test process killed while a disk-full test's image was attached (`DiskImage`) leaves the volume mounted in its
    /// run folder, and a folder holding a mount point cannot be deleted: the next run's sweep detaches the volume and
    /// then deletes the folder. The stand-in `mount` lists the volume and the stand-in `hdiutil` records the detach;
    /// a file under the mount point is immutable until the detach, so a sweep that deleted before detaching would fail
    /// to delete the folder, as it would on a real mount.
    @Test func runnerDetachesAStandInVolumeAndDeletesItsFolder() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        let abandoned = Self.testTmp(of: repository).appending(path: "run-killed", directoryHint: .isDirectory)
        let volume = abandoned.appending(path: "test-scratch/4242-0000beef/disk/volume", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: abandoned.appending(path: "tmp"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: volume, withIntermediateDirectories: true)
        try Data().write(to: abandoned.appending(path: "run.lock"))
        let sentinel = volume.appending(path: "store.sqlite")
        try Data("on the volume".utf8).write(to: sentinel)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: sentinel.path(percentEncoded: false))
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: sentinel.path(percentEncoded: false)) }
        let point = String(volume.path(percentEncoded: false).dropLast())
        try "/dev/disk9s1 on \(point) (apfs, local, nodev, nosuid, journaled, noowners, nobrowse)\n"
            .write(to: repository.mounts, atomically: true, encoding: .utf8)
        let environment = repository.environment.merging(["FABRIC_TUWUNEL": "/nonexistent/tuwunel"]) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["unit"], environment: environment)
        let detaches = try repository.lines(of: repository.hdiutilLog)
        let folderLeft = FileManager.default.fileExists(atPath: abandoned.path(percentEncoded: false))

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("tuwunel is missing"))
        #expect(!result.standardError.contains("cannot delete the abandoned run folder"))
        #expect(detaches == ["detach -force -quiet \(point)"])
        #expect(try repository.lines(of: repository.mounts).isEmpty)
        #expect(!folderLeft)
    }

    /// A run that fails in its preflight still deletes its temporary folder.
    @Test func runnerDeletesItsTemporaryFolderWhenThePreflightFails() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        let environment = repository.environment.merging(["FABRIC_TUWUNEL": "/nonexistent/tuwunel"]) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["unit"], environment: environment)
        let left =
            (try? FileManager.default.contentsOfDirectory(atPath: Self.testTmp(of: repository).path(percentEncoded: false))) ?? []

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("tuwunel is missing"))
        #expect(left == [".runs.lock"])
    }

    /// `.build/test-tmp` of the stand-ins' throwaway repository.
    private static func testTmp(of repository: RunnerStandIns) -> URL {
        repository.runner.deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: ".build/test-tmp", directoryHint: .isDirectory)
    }
}

/// A Perl process holding an exclusive `flock` on a file until its standard input closes: a process of a killed
/// run that still holds that run's lock. It holds no slot of ``ChildLimiter``: it lives for the whole test, while the
/// test's own runs need slots.
struct FlockHolder {
    /// The Perl process.
    let process: Process
    /// Its standard input; closing it ends the process.
    let input: Pipe
    /// The holder's exit, which its termination handler signals.
    let exit: ChildExit

    /// The holder's program: lock the file named by the first argument, say so, wait for the end of input.
    private static let program = """
        use Fcntl qw(:flock);
        open(my $lock, "<", $ARGV[0]) or die "open: $!";
        flock($lock, LOCK_EX | LOCK_NB) or die "flock: $!";
        $| = 1;
        print "locked\\n";
        my $line = <STDIN>;
        exit 0;
        """

    /// Starts a holder of `lock` and returns once it holds the lock (it printed `locked`), suspended while it waits.
    static func start(holding lock: URL) async throws -> FlockHolder {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/perl")
        process.arguments = ["-e", program, lock.path(percentEncoded: false)]
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let exit = ChildExit()
        process.terminationHandler = { _ in exit.signal() }
        try process.run()
        var said = ""
        for try await line in output.fileHandleForReading.bytes.lines {
            said = line
            break
        }
        guard said == "locked" else {
            process.terminate()
            await exit.wait()
            throw HolderError.didNotLock(said)
        }
        return FlockHolder(process: process, input: input, exit: exit)
    }

    /// Closes the holder's input and waits, suspended, for it to exit, which releases the lock.
    func finish() async throws {
        try input.fileHandleForWriting.close()
        await exit.wait()
    }

    /// Why a holder could not be started.
    enum HolderError: Error {
        /// The holder ended or printed something else before taking the lock.
        case didNotLock(String)
    }
}
