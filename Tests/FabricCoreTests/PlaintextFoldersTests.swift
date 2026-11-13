import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// Fabric's decrypted bytes live in `<temporary>/Fabric/<pid>/` (ES 1.5.6), and nothing but the one-time pass for older
/// builds' `Fabric-<pid>` folders ever lists the temporary folder itself: the user's temporary folder is shared with
/// every app (53,614 entries on the owner's Mac on 2026-11-13), and listing it held a launch up to a minute. Every listing
/// here goes through a counting seam, which names each folder listed; the temporary folder holds entries of other apps.
@Suite(.scratchDirectory)
struct PlaintextFoldersTests {
    /// A process that no longer runs: no process can have the largest process ID.
    static let ended: Int32 = .max - 1

    /// Creating the process's folder and sweeping the folders of ended processes list `Fabric/` only, never the
    /// temporary folder; the ended process's folder goes, the own and a running process's stay.
    @Test func sweepListsFabricsFolderOnlyAndRemovesEndedProcesses() throws {
        // Arrange
        let (folders, listed) = try Self.crowded()
        let own = try folders.ensureProcessFolder()
        try folders.ensureProcessFolder(Self.ended)
        try folders.ensureProcessFolder(1)

        // Act
        let removed = folders.sweepEnded()
        let lists = listed.folders

        // Assert
        #expect(removed == 1)
        #expect(!lists.contains(folders.root.standardizedFileURL))
        #expect(lists == [folders.fabric.standardizedFileURL])
        #expect(FileManager.default.fileExists(atPath: own.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: folders.process(Self.ended).path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: folders.process(1).path(percentEncoded: false)))
    }

    /// `Fabric/` and a process's folder are `0700`, and `Fabric/` is kept out of backups.
    @Test func foldersAreOwnerOnlyAndOutOfBackups() throws {
        // Arrange
        let (folders, _) = try Self.crowded()

        // Act
        let own = try folders.ensureProcessFolder()
        let fabric = try FileManager.default.attributesOfItem(atPath: folders.fabric.path(percentEncoded: false))
        let process = try FileManager.default.attributesOfItem(atPath: own.path(percentEncoded: false))
        let excluded = try folders.fabric.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup

        // Assert
        #expect((fabric[.posixPermissions] as? Int) == 0o700)
        #expect((process[.posixPermissions] as? Int) == 0o700)
        #expect(excluded == true)
    }

    /// The pass for older builds is the one that lists the temporary folder: it removes an ended process's
    /// `Fabric-<pid>` folder there and leaves a running one's and everything else.
    @Test func legacyPassRemovesOldFoldersOfEndedProcesses() throws {
        // Arrange
        let (folders, listed) = try Self.crowded()
        let old = folders.root.appending(path: "Fabric-\(Self.ended)", directoryHint: .isDirectory)
        let running = folders.root.appending(path: "Fabric-1", directoryHint: .isDirectory)
        for folder in [old, running] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        // Act
        let removed = folders.sweepLegacy()
        let lists = listed.folders

        // Assert
        #expect(removed == 1)
        #expect(lists == [folders.root.standardizedFileURL])
        #expect(!FileManager.default.fileExists(atPath: old.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: running.path(percentEncoded: false)))
    }

    /// A temporary folder holding entries of other apps, and the log of the folders each listing named.
    static func crowded() throws -> (PlaintextFolders, ListingLog) {
        let root = try TestScratch.newFolder(named: "temporary")
        for index in 0..<100 {
            FileManager.default.createFile(atPath: root.appending(path: "other-\(index)").path(percentEncoded: false), contents: nil)
        }
        let listed = ListingLog()
        let listing = DirectoryListing { folder in
            listed.record(folder)
            return DirectoryListing.system.names(folder)
        }
        return (PlaintextFolders(root: root, listing: listing), listed)
    }
}

/// The folders a counting `DirectoryListing` was asked to list, in order.
final class ListingLog: Sendable {
    /// The folders listed.
    private let state = Mutex<[URL]>([])

    /// Nothing listed.
    init() {}

    /// Records a listing of `folder`.
    func record(_ folder: URL) {
        state.withLock { $0.append(folder.standardizedFileURL) }
    }

    /// The folders listed so far.
    var folders: [URL] {
        state.withLock { $0 }
    }
}
