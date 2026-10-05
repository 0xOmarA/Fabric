import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test.sh` keeps every temporary file of a run inside the repository: lint, `swift build`, `swift test`
/// and the bench get `TMPDIR` and the scratch facility's root (`FABRIC_TEST_SCRATCH_ROOT`) in a folder of the run
/// under `.build/test-tmp`, which the run deletes when it ends, and a folder whose run was killed goes at the next
/// run's start.
@Suite(.scratchDirectory)
struct RunnerTemporaryFolderTests {
    /// Every tool the run starts sees the same existing run folder inside the throwaway repository, and the
    /// folder is gone once the run ended.
    @Test func runnerGivesEveryToolATemporaryFolderOfItsRunInsideTheRepositoryAndDeletesIt() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        let testTmp = Self.testTmp(of: repository)

        // Act
        let result = try Tooling.run(repository.runner, arguments: ["unit"], environment: repository.environment)
        let calls = try repository.lines(of: repository.environmentLog).map { $0.split(separator: "\t").map(String.init) }
        let left = (try? FileManager.default.contentsOfDirectory(atPath: testTmp.path(percentEncoded: false))) ?? []

        // Assert
        #expect(result.status == 0)
        #expect(calls.map { $0.first ?? "" } == ["lint", "swift", "swift", "swift"])
        #expect(calls.allSatisfy { $0.count == 4 && $0[3] == "present" })
        let runFolders = Set(calls.compactMap { $0.count == 4 ? URL(filePath: $0[1]).deletingLastPathComponent().path() : nil })
        #expect(runFolders.count == 1)
        let runFolder = try #require(runFolders.first)
        #expect(runFolder.hasPrefix(testTmp.path(percentEncoded: false) + "run-"))
        #expect(calls.allSatisfy { $0.count == 4 && $0[1] == runFolder + "tmp" && $0[2] == runFolder + "test-scratch" })
        #expect(left.isEmpty)
    }

    /// A run folder whose runner is no longer alive (a killed run) is deleted when the next run starts; the
    /// folder of a live runner stays.
    @Test func runnerDeletesTheTemporaryFolderOfARunWhoseRunnerIsGone() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        let testTmp = Self.testTmp(of: repository)
        let dead = testTmp.appending(path: "run-\(try Self.deadProcessIdentifier())", directoryHint: .isDirectory)
        let live = testTmp.appending(path: "run-\(getpid())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dead.appending(path: "tmp/TemporaryDirectory.abc"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: live.appending(path: "tmp"), withIntermediateDirectories: true)

        // Act
        let result = try Tooling.run(repository.runner, arguments: ["unit"], environment: repository.environment)
        let left = try FileManager.default.contentsOfDirectory(atPath: testTmp.path(percentEncoded: false)).sorted()

        // Assert
        #expect(result.status == 0)
        #expect(left == ["run-\(getpid())"])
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
        #expect(left.isEmpty)
    }

    /// `.build/test-tmp` of the stand-ins' throwaway repository.
    private static func testTmp(of repository: RunnerStandIns) -> URL {
        repository.runner.deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: ".build/test-tmp", directoryHint: .isDirectory)
    }

    /// The pid of a process that has already exited.
    private static func deadProcessIdentifier() throws -> Int32 {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/true")
        try process.run()
        process.waitUntilExit()
        return process.processIdentifier
    }
}
