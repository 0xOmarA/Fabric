import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test.sh` keeps every temporary file of a run inside the repository: lint, `swift build`, `swift test`
/// and the bench get `TMPDIR` and the scratch facility's root (`FABRIC_TEST_SCRATCH_ROOT`) in a folder of the run
/// under `.build/test-tmp`, which the run deletes when it ends, and a folder whose run was killed goes at the next
/// run's start.
@Suite(.scratchDirectory)
struct RunnerTemporaryFolderTests {
    /// Every tool the run starts (in `all`: lint, the build, the bin-path query and the nine `swift test` calls)
    /// sees the same existing run folder inside the throwaway repository and inherits the run folder's lock, and the
    /// folder is gone once the run ended.
    @Test func runnerGivesEveryToolATemporaryFolderOfItsRunInsideTheRepositoryAndDeletesIt() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        let testTmp = Self.testTmp(of: repository)

        // Act
        let result = try Tooling.run(repository.runner, arguments: ["all"], environment: repository.environment)
        let calls = try repository.lines(of: repository.environmentLog).map { $0.split(separator: "\t").map(String.init) }
        let left = (try? FileManager.default.contentsOfDirectory(atPath: testTmp.path(percentEncoded: false))) ?? []

        // Assert
        #expect(result.status == 0)
        #expect(calls.map { $0.first ?? "" } == ["lint"] + Array(repeating: "swift", count: 11))
        #expect(calls.allSatisfy { $0.count == 5 && $0[3] == "present" && $0[4] == "inherited" })
        let runFolders = Set(calls.compactMap { $0.count == 5 ? URL(filePath: $0[1]).deletingLastPathComponent().path() : nil })
        #expect(runFolders.count == 1)
        let runFolder = try #require(runFolders.first)
        #expect(runFolder.hasPrefix(testTmp.path(percentEncoded: false) + "run-"))
        #expect(calls.allSatisfy { $0.count == 5 && $0[1] == runFolder + "tmp" && $0[2] == runFolder + "test-scratch" })
        #expect(left == [".runs.lock"])
    }

    /// A runner killed with `SIGKILL` leaves its tools running with their temporary files in its folder, so the
    /// next run keeps a run folder while a live process holds its run lock (a `swift test` that inherited it) or
    /// the lock of a test process folder inside it, and deletes it once they are gone. A folder whose locks are
    /// free goes even when its name holds the pid of a live process (pids are reused).
    @Test func runnerKeepsTheFolderOfAKilledRunWhileItsProcessesLiveAndDeletesItAfterwards() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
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
        let toolHolder = try FlockHolder.start(holding: orphanedTool.appending(path: "run.lock"))
        let testHolder = try FlockHolder.start(holding: testLock)

        // Act
        let whileAlive = try Tooling.run(repository.runner, arguments: ["unit"], environment: repository.environment)
        let leftWhileAlive = try FileManager.default.contentsOfDirectory(atPath: testTmp.path(percentEncoded: false)).sorted()
        let keptFiles = (try? FileManager.default.contentsOfDirectory(atPath: orphanedTool.appending(path: "tmp").path(percentEncoded: false))) ?? []
        try toolHolder.finish()
        try testHolder.finish()
        let afterwards = try Tooling.run(repository.runner, arguments: ["unit"], environment: repository.environment)
        let leftAfterwards = try FileManager.default.contentsOfDirectory(atPath: testTmp.path(percentEncoded: false)).sorted()

        // Assert
        #expect(whileAlive.status == 0)
        #expect(leftWhileAlive.filter { $0.hasPrefix("run-") } == ["run-orphaned", "run-testing"])
        #expect(keptFiles == ["TemporaryDirectory.abc"])
        #expect(afterwards.status == 0)
        #expect(leftAfterwards.filter { $0.hasPrefix("run-") }.isEmpty)
    }

    /// A test process killed while a disk-full test's image was attached (`DiskImage`) leaves the volume mounted in its
    /// run folder, and a folder holding a mount point cannot be deleted: the next run detaches the volume and then
    /// deletes the folder.
    @Test func runnerDetachesAVolumeAKilledTestLeftMountedAndDeletesItsFolder() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        let abandoned = Self.testTmp(of: repository).appending(path: "run-killed", directoryHint: .isDirectory)
        let disk = abandoned.appending(path: "test-scratch/4242-0000beef/disk", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: abandoned.appending(path: "tmp"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: disk.appending(path: "volume"), withIntermediateDirectories: true)
        try Data().write(to: abandoned.appending(path: "run.lock"))
        let image = disk.appending(path: "volume.dmg").path(percentEncoded: false)
        let mountPoint = disk.appending(path: "volume").path(percentEncoded: false)
        let hdiutil = URL(filePath: "/usr/bin/hdiutil")
        let created = try Tooling.run(hdiutil, arguments: ["create", "-size", "16m", "-fs", "APFS", "-volname", "FabricKilled", "-quiet", image])
        let attached = try Tooling.run(hdiutil, arguments: ["attach", "-nobrowse", "-noverify", "-mountpoint", mountPoint, "-quiet", image])
        defer { _ = try? Tooling.run(hdiutil, arguments: ["detach", "-force", "-quiet", mountPoint]) }
        let mountedBefore = try Self.mountPoints().contains(mountPoint)

        // Act
        let result = try Tooling.run(repository.runner, arguments: ["unit"], environment: repository.environment)
        let mountedAfter = try Self.mountPoints().contains(mountPoint)
        let folderLeft = FileManager.default.fileExists(atPath: abandoned.path(percentEncoded: false))

        // Assert
        #expect(created.status == 0 && attached.status == 0 && mountedBefore, "the volume was not mounted: \(created.standardError) \(attached.standardError)")
        #expect(result.status == 0)
        #expect(!result.standardError.contains("cannot delete the abandoned run folder"))
        #expect(!mountedAfter)
        #expect(!folderLeft)
    }

    /// A run that fails in its preflight still deletes its temporary folder.
    @Test func runnerDeletesItsTemporaryFolderWhenThePreflightFails() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        let environment = repository.environment.merging(["FABRIC_TUWUNEL": "/nonexistent/tuwunel"]) { _, new in new }

        // Act
        let result = try Tooling.run(repository.runner, arguments: ["unit"], environment: environment)
        let left =
            (try? FileManager.default.contentsOfDirectory(atPath: Self.testTmp(of: repository).path(percentEncoded: false))) ?? []

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("tuwunel is missing"))
        #expect(left == [".runs.lock"])
    }

    /// The mount points `mount` lists now.
    private static func mountPoints() throws -> [String] {
        let listing = try Tooling.run(URL(filePath: "/sbin/mount"))
        return listing.standardOutput.split(separator: "\n").compactMap { line in
            guard let on = line.range(of: " on "), let options = line.range(of: " (", options: .backwards) else {
                return nil
            }
            return String(line[on.upperBound..<options.lowerBound])
        }
    }

    /// `.build/test-tmp` of the stand-ins' throwaway repository.
    private static func testTmp(of repository: RunnerStandIns) -> URL {
        repository.runner.deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: ".build/test-tmp", directoryHint: .isDirectory)
    }
}

/// A Perl process holding an exclusive `flock` on a file until its standard input closes: a process of a killed
/// run that still holds that run's lock.
struct FlockHolder {
    /// The Perl process.
    let process: Process
    /// Its standard input; closing it ends the process.
    let input: Pipe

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

    /// Starts a holder of `lock` and returns once it holds the lock (it prints `locked`).
    static func start(holding lock: URL) throws -> FlockHolder {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/perl")
        process.arguments = ["-e", program, lock.path(percentEncoded: false)]
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        var received = Data()
        while !received.contains(UInt8(ascii: "\n")) {
            let chunk = output.fileHandleForReading.availableData
            guard !chunk.isEmpty else {
                break
            }
            received.append(chunk)
        }
        guard String(decoding: received, as: UTF8.self) == "locked\n" else {
            process.terminate()
            process.waitUntilExit()
            throw HolderError.didNotLock(String(decoding: received, as: UTF8.self))
        }
        return FlockHolder(process: process, input: input)
    }

    /// Closes the holder's input and waits for it to exit, which releases the lock.
    func finish() throws {
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
    }

    /// Why a holder could not be started.
    enum HolderError: Error {
        /// The holder ended or printed something else before taking the lock.
        case didNotLock(String)
    }
}
