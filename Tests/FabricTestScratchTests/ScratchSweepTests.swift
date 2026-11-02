import Darwin
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// `ScratchSweep` and `ProcessScratchFolder`: a sweep deletes what dead processes left and never what a live
/// process holds. Every test sweeps a root of its own inside its scratch scope, so no other process's sweep of
/// the real root can interfere.
@Suite(.scratchDirectory)
struct ScratchSweepTests {
    /// A child process claims a folder through the facility, writes into it and dies of `SIGKILL` (no exit
    /// handler runs); the next sweep deletes its folder and lock.
    @Test func sweepRemovesTheFolderOfAProcessThatWasKilled() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "root")
        let rootPath = root.path(percentEncoded: false)

        // Act
        await #expect(processExitsWith: .signal(SIGKILL)) { [rootPath = rootPath as String] in
            let claimed = try ProcessScratchFolder.claim(in: URL(filePath: rootPath, directoryHint: .isDirectory))
            try Data("left behind".utf8).write(to: claimed.folder.appending(path: "store.sqlite"))
            Scratch.killItselfNow()
        }
        let left = try Scratch.names(in: root)
        let report = ScratchSweep.run(in: root)
        let after = try Scratch.names(in: root)

        // Assert
        #expect(left.count == 2)
        #expect(left.filter { $0.hasSuffix(".lock") }.map { String($0.dropLast(5)) } == report.removed)
        #expect(report.removed.count == 1)
        #expect(report.kept.isEmpty)
        #expect(after.isEmpty)
    }

    /// While another live process holds a folder's lock the sweep keeps the folder untouched; once that process
    /// exits, the next sweep deletes it.
    @Test func sweepKeepsTheFolderOfALiveProcessAndRemovesItAfterTheProcessEnds() throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "root")
        let name = "424242-0000beef"
        try FileManager.default.createDirectory(at: root.appending(path: name), withIntermediateDirectories: false)
        try Data("live".utf8).write(to: root.appending(path: "\(name)/data"))
        try Data().write(to: root.appending(path: "\(name).lock"))
        let holder = try LockHolder.start(holding: root.appending(path: "\(name).lock"))

        // Act
        let whileAlive = ScratchSweep.run(in: root)
        let survivor = try Scratch.names(in: root.appending(path: name))
        try holder.finish()
        let afterExit = ScratchSweep.run(in: root)

        // Assert
        #expect(whileAlive.kept == [name])
        #expect(whileAlive.removed.isEmpty)
        #expect(survivor == ["data"])
        #expect(afterExit.removed == [name])
        #expect(try Scratch.names(in: root).isEmpty)
    }

    /// Leftovers of every kind go: a dead process's folder and lock, a lock whose folder is gone, a folder whose
    /// lock is gone, and the staging lock of an interrupted claim; files that are no process entries stay.
    @Test func sweepRemovesEveryLeftoverWithoutALiveHolder() throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "root")
        let manager = FileManager.default
        try manager.createDirectory(at: root.appending(path: "1-00000001"), withIntermediateDirectories: false)
        try Data().write(to: root.appending(path: "1-00000001.lock"))
        try Data().write(to: root.appending(path: "2-00000002.lock"))
        try manager.createDirectory(at: root.appending(path: "3-00000003/deep"), withIntermediateDirectories: true)
        try Data().write(to: root.appending(path: ".4-00000004.lock-new"))
        try Data("not a process entry".utf8).write(to: root.appending(path: "notes.txt"))

        // Act
        let report = ScratchSweep.run(in: root)

        // Assert
        #expect(Set(report.removed) == ["1-00000001", "2-00000002", "3-00000003", "4-00000004"])
        #expect(report.kept.isEmpty)
        #expect(try Scratch.names(in: root) == ["notes.txt"])
    }

    /// A root can be a folder other tools share (`FABRIC_TEST_SCRATCH_ROOT=<repository>/.build`), so a sweep
    /// deletes only entries named like the facility's own: build folders, other tools' lock files (even a
    /// `debug.lock` beside `debug/`), hidden files and names that merely look similar all stay.
    @Test func sweepLeavesEveryEntryItDidNotNameAlone() throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "root")
        let manager = FileManager.default
        let foreignFolders = ["debug", "checkouts", "artifacts", "12-abc", "12-0000ABCD", "12-0000abcd-x", "x12-0000abcd", "-0000abcd"]
        for folder in foreignFolders {
            try manager.createDirectory(at: root.appending(path: "\(folder)/inside"), withIntermediateDirectories: true)
        }
        let foreignFiles = ["debug.lock", "build.lock", ".debug.lock-new", ".12-abc.lock-new", "12-0000ABCD.lock"]
        for file in foreignFiles {
            try Data().write(to: root.appending(path: file))
        }
        try manager.createDirectory(at: root.appending(path: "7-0000abcd"), withIntermediateDirectories: false)
        try Data().write(to: root.appending(path: "7-0000abcd.lock"))

        // Act
        let report = ScratchSweep.run(in: root)

        // Assert
        #expect(report.removed == ["7-0000abcd"])
        #expect(report.entries.map(\.name) == ["7-0000abcd"])
        #expect(try Scratch.names(in: root) == (foreignFolders + foreignFiles).sorted())
        #expect(try foreignFolders.allSatisfy { try Scratch.names(in: root.appending(path: $0)) == ["inside"] })
    }

    /// A claimed folder survives sweeps for as long as its claim is held (even a sweep in the same process),
    /// and releasing the claim deletes the folder and its lock.
    @Test func claimedFolderSurvivesSweepsUntilItsReleaseDeletesIt() throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "root")
        let claimed = try ProcessScratchFolder.claim(in: root)
        try Data().write(to: claimed.folder.appending(path: "file"))

        // Act
        let report = ScratchSweep.run(in: root)
        let whileClaimed = try Scratch.names(in: root)
        claimed.release()
        let afterRelease = try Scratch.names(in: root)

        // Assert
        #expect(report.kept == [claimed.name])
        #expect(whileClaimed == [claimed.name, "\(claimed.name).lock"])
        #expect(claimed.name.hasPrefix("\(getpid())-"))
        #expect(afterRelease.isEmpty)
    }
}

/// `Scratch.killItselfNow()`: an exit-test body that kills its own process must not return before the signal lands.
struct SelfKillTests {
    /// A `SIGKILL` that another thread of the child delivers ends the child, because the body waits in
    /// `awaitTermination()`; a body that returned instead would usually let Swift Testing exit with `EXIT_SUCCESS`
    /// first, the race behind the killed-process sweep test's flaky failures.
    @Test func childKilledFromAnotherThreadDiesOfTheSignalInsteadOfExitingNormally() async {
        // Arrange
        let expected = ExitTest.Condition.signal(SIGKILL)

        // Act
        let result = await #expect(processExitsWith: expected) {
            let killer = Thread { kill(getpid(), SIGKILL) }
            killer.start()
            Scratch.awaitTermination()
        }

        // Assert
        #expect(result?.exitStatus == .signal(SIGKILL))
    }
}

/// `.scratchDirectory`: each test case runs in a scope of its own, and errors pass through unchanged.
struct ScratchDirectoryTraitTests {
    /// The trait's scope gives the case a folder that exists while it runs and is deleted when it ends.
    @Test func traitScopesATestCaseAndDeletesItsFolderAfterwards() async throws {
        // Arrange
        let trait = ScratchDirectoryTrait()
        let test = try #require(Test.current)
        let seen = Mutex<[URL]>([])

        // Act
        try await trait.provideScope(for: test, testCase: Test.Case.current) {
            let folder = try TestScratch.folder()
            try Data().write(to: folder.appending(path: "inside"))
            seen.withLock { $0.append(folder) }
        }
        let folders = seen.withLock { $0 }

        // Assert
        #expect(folders.count == 1)
        #expect(folders.allSatisfy { $0.lastPathComponent.hasPrefix("traitScopesATestCaseAndDeletesItsFolderA") })
        #expect(folders.allSatisfy { !Scratch.exists($0) })
    }

    /// The trait runs the case as its test, by the ID Swift Testing writes into the event stream, so the harness's
    /// pending waits name it; outside the trait no test is named.
    @Test func traitRunsTheCaseAsItsTestByItsEventStreamID() async throws {
        // Arrange
        let trait = ScratchDirectoryTrait()
        let test = try #require(Test.current)
        let seen = Mutex<[RunningTest]>([])
        let outside = RunningTest.current

        // Act
        try await trait.provideScope(for: test, testCase: Test.Case.current) {
            seen.withLock { $0.append(RunningTest.current) }
        }
        let inside = seen.withLock { $0 }

        // Assert
        #expect(outside == .outsideAnyTest)
        #expect(inside == [.test(id: String(describing: test.id))])
        #expect(String(describing: test.id).hasPrefix(
            "FabricTestScratchTests.ScratchDirectoryTraitTests/traitRunsTheCaseAsItsTestByItsEventStreamID()/ScratchSweepTests.swift:"))
    }

    /// A case's own error leaves the scope as it was thrown, so Swift Testing reports the real failure.
    @Test func traitRethrowsTheCaseErrorUnchanged() async throws {
        // Arrange
        let trait = ScratchDirectoryTrait()
        let test = try #require(Test.current)

        // Act
        let failure = await #expect(throws: Marker.self) {
            try await trait.provideScope(for: test, testCase: Test.Case.current) { throw Marker(code: 3) }
        }

        // Assert
        #expect(failure == Marker(code: 3))
    }

    /// Only test cases get scopes: a suite or a test function as a whole gets none.
    @Test func traitScopesTestCasesOnly() throws {
        // Arrange
        let trait = ScratchDirectoryTrait()
        let test = try #require(Test.current)

        // Act
        let whole = trait.scopeProvider(for: test, testCase: nil)
        let single = trait.scopeProvider(for: test, testCase: Test.Case.current)

        // Assert
        #expect(whole == nil)
        #expect(single != nil)
    }
}
