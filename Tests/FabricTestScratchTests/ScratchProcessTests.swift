import Darwin
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// What a test process does with its own folder: its first use of the facility sweeps what dead processes left in its
/// root, it never lets a child inherit its lock, and it deletes its folder when it exits normally. The children are
/// exit-test processes, which start with no folder of their own and share this process's root unless they name another.
@Suite(.scratchDirectory)
struct ScratchProcessTests {
    /// A process's first use of the facility claims its own folder and sweeps the root: the folder and free lock a
    /// dead process left are gone, and the new process folder and its lock are all that is left. The root is a
    /// private folder of this test, which no other test or child process sweeps, so only this first use decides.
    @Test func firstUseOfAPrivateRootClaimsItsFolderAndSweepsWhatADeadProcessLeft() throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "root")
        let leftover = "1-0000dead"
        let deadFolder = root.appending(path: leftover, directoryHint: .isDirectory)
        let deadLock = root.appending(path: "\(leftover).lock", directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: deadFolder, withIntermediateDirectories: false)
        try Data("abandoned".utf8).write(to: deadFolder.appending(path: "store.sqlite"))
        try Data().write(to: deadLock)

        // Act
        let claimed = try ProcessScratch.firstUse(of: root)
        defer { claimed.release() }
        let left = try Scratch.names(in: root)

        // Assert
        #expect(left == [claimed.name, "\(claimed.name).lock"].sorted())
        #expect(Scratch.exists(claimed.folder))
    }

    /// A fresh process's real first use of the facility (`TestScratch.processFolder()`, nothing called by hand)
    /// claims its folder in its root and sweeps that root: in an exit-test child whose root is a private folder of
    /// this test, the folder and free lock a dead process left are gone, the child's own folder was made there, and
    /// its normal exit deleted that folder and lock, so the root is empty. The child names the root
    /// (`ProcessScratch.useRoot(_:)`) before it first touches the facility, and no other process uses that root, so
    /// only the child's first use can have swept it.
    @Test func firstUseInAFreshProcessSweepsWhatADeadProcessLeftInItsPrivateRoot() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "root")
        let rootPath = root.path(percentEncoded: false)
        let leftover = "1-0000dead"
        let deadFolder = root.appending(path: leftover, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: deadFolder, withIntermediateDirectories: false)
        try Data("abandoned".utf8).write(to: deadFolder.appending(path: "store.sqlite"))
        try Data().write(to: root.appending(path: "\(leftover).lock", directoryHint: .notDirectory))
        let marker = "process-folder="

        // Act
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) { [rootPath = rootPath as String] in
            try ProcessScratch.useRoot(URL(filePath: rootPath, directoryHint: .isDirectory))
            let folder = try TestScratch.processFolder()
            print("process-folder=\(folder.path(percentEncoded: false))")
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        let reported = output.split(separator: "\n").first { $0.hasPrefix(marker) }.map { String($0.dropFirst(marker.count)) }
        let left = try Scratch.names(in: root)

        // Assert
        let folder = try #require(reported).trimmingSuffix("/")
        #expect(URL(filePath: folder).deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL)
        #expect(left.isEmpty)
    }

    /// The descriptor that holds a process folder's lock is close-on-exec, so a server, peer or exit-test child
    /// the process spawns never holds a copy that keeps the folder alive after the process died.
    @Test func lockOfAClaimedFolderIsNeverInheritedByChildren() throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "root")
        let claimed = try ProcessScratchFolder.claim(in: root)
        defer { claimed.release() }
        let lockInode = try Scratch.inode(of: claimed.lockFile)

        // Act
        let holders = Scratch.openDescriptors().filter { Scratch.inode(ofDescriptor: $0) == lockInode }
        let flags = holders.map { fcntl($0, F_GETFD) }

        // Assert
        #expect(holders.count == 1)
        #expect(flags.allSatisfy { $0 >= 0 && $0 & FD_CLOEXEC != 0 })
    }

    /// A process that exits normally deletes its own folder and lock, with everything still inside.
    @Test func normalExitDeletesTheProcessFolder() async throws {
        // Arrange
        let root = try ScratchRoot.resolve(environment: ProcessInfo.processInfo.environment)
        let marker = "process-folder="

        // Act
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) {
            let folder = try TestScratch.processFolder()
            try Data("left for the exit".utf8).write(to: folder.appending(path: "unscoped.bin"))
            print("process-folder=\(folder.path(percentEncoded: false))")
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        let reported = output.split(separator: "\n").first { $0.hasPrefix(marker) }.map { String($0.dropFirst(marker.count)) }
        let folder = try #require(reported).trimmingSuffix("/")

        // Assert
        #expect(URL(filePath: folder).deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL)
        #expect(!FileManager.default.fileExists(atPath: folder))
        #expect(!FileManager.default.fileExists(atPath: folder + ".lock"))
    }
}

extension String {
    /// The string without one trailing `suffix`, if it ends with it.
    fileprivate func trimmingSuffix(_ suffix: String) -> String {
        hasSuffix(suffix) ? String(dropLast(suffix.count)) : self
    }
}
