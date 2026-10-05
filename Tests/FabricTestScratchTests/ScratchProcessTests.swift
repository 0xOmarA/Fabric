import Darwin
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// What a test process does with its own folder in the real root: it sweeps dead siblings on first use, never
/// lets a child inherit its lock, and deletes its folder when it exits normally. The children are exit-test
/// processes, which start with no folder of their own and share this process's root.
@Suite(.scratchDirectory)
struct ScratchProcessTests {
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

    /// A process's first use of the facility sweeps the root: a folder a dead process left (its lock is free)
    /// is gone once a fresh child process asked for its own folder and exited.
    @Test func firstUseOfTheFacilitySweepsWhatADeadProcessLeft() async throws {
        // Arrange
        _ = try TestScratch.processFolder()
        let root = try ScratchRoot.resolve(environment: ProcessInfo.processInfo.environment)
        let random = String(UInt32.random(in: 0...UInt32.max), radix: 16)
        let leftover = "1-" + String(repeating: "0", count: 8 - random.count) + random
        let folder = root.appending(path: leftover, directoryHint: .isDirectory)
        let lock = root.appending(path: "\(leftover).lock", directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("abandoned".utf8).write(to: folder.appending(path: "store.sqlite"))
        try Data().write(to: lock)
        let plantedBefore = Scratch.exists(folder) && Scratch.exists(lock)

        // Act
        await #expect(processExitsWith: .success) {
            _ = try TestScratch.processFolder()
        }

        // Assert
        #expect(plantedBefore)
        #expect(!Scratch.exists(folder))
        #expect(!Scratch.exists(lock))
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
