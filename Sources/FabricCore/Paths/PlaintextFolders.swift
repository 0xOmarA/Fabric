package import Foundation

/// Where Fabric keeps decrypted and rewritten bytes while they are used (ES 1.5.6, DC 12.5): one folder of Fabric's own
/// inside a temporary folder, `<root>/Fabric/`, and in it one folder per process, `<root>/Fabric/<pid>/`. Both are
/// `0700`, `Fabric/` is kept out of backups, and every file in a process's folder is `0600` with a random name.
///
/// The sweeps list `Fabric/` only, never the temporary folder itself: the user's temporary folder is shared with every
/// app and holds tens of thousands of entries (53,614 measured on 2026-11-13, where listing it held a launch up to a
/// minute), and a person waits on the launch. Only `sweepLegacy()`, for the `Fabric-<pid>` folders that builds before
/// this layout left directly in the temporary folder, lists the root; it runs once, off the launch path.
///
/// Every listing goes through `listing`, the seam a test counts listings with.
///
/// ```swift
/// let folders = PlaintextFolders(root: FileManager.default.temporaryDirectory)
/// let mine = try folders.ensureProcessFolder()
/// folders.sweepEnded()
/// ```
package struct PlaintextFolders: Sendable {
    /// The temporary folder the layout lives in.
    package let root: URL
    /// Lists a folder's entries.
    package let listing: DirectoryListing

    /// The layout inside `root`, listing through `listing`.
    package init(root: URL, listing: DirectoryListing = .system) {
        self.root = root
        self.listing = listing
    }

    /// The name of Fabric's folder in the temporary folder.
    package static let folderName = "Fabric"
    /// The prefix of the per-process folders older builds left in the temporary folder itself.
    package static let legacyPrefix = "Fabric-"

    /// `<root>/Fabric/`.
    package var fabric: URL {
        root.appending(path: Self.folderName, directoryHint: .isDirectory)
    }

    /// The folder of process `pid`, `<root>/Fabric/<pid>/`.
    package func process(_ pid: Int32) -> URL {
        fabric.appending(path: String(pid), directoryHint: .isDirectory)
    }

    /// This process's folder.
    package var own: URL {
        process(ProcessInfo.processInfo.processIdentifier)
    }

    /// Creates the folder of process `pid` (this process's unless a test names another) if it is missing (`0700`, in a
    /// `0700` `Fabric/` kept out of backups) and returns it.
    @discardableResult
    package func ensureProcessFolder(_ pid: Int32 = ProcessInfo.processInfo.processIdentifier) throws -> URL {
        if !FileManager.default.fileExists(atPath: fabric.path(percentEncoded: false)) {
            try FileManager.default.createDirectory(at: fabric, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var excluded = URLResourceValues()
            excluded.isExcludedFromBackup = true
            var folder = fabric
            try? folder.setResourceValues(excluded)
        }
        let folder = process(pid)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return folder
    }

    /// Deletes the folders in `Fabric/` of the processes `isRunning` says no longer run (a crash or a kill left them),
    /// never this process's; lists `Fabric/` only. How many it deleted.
    @discardableResult
    package func sweepEnded(isRunning: (Int32) -> Bool = PlaintextFolders.isRunning) -> Int {
        let ownID = ProcessInfo.processInfo.processIdentifier
        let ended = listing.names(fabric).compactMap(Int32.init).filter { $0 > 0 && $0 != ownID && !isRunning($0) }
        ended.forEach { try? FileManager.default.removeItem(at: process($0)) }
        return ended.count
    }

    /// Deletes the `Fabric-<pid>` folders older builds left directly in the temporary folder, of processes that no
    /// longer run. The one listing of the temporary folder itself: run it once, never on a path a person waits on.
    @discardableResult
    package func sweepLegacy(isRunning: (Int32) -> Bool = PlaintextFolders.isRunning) -> Int {
        let ownID = ProcessInfo.processInfo.processIdentifier
        let ended = listing.names(root).compactMap { name -> String? in
            guard name.hasPrefix(Self.legacyPrefix), let pid = Int32(name.dropFirst(Self.legacyPrefix.count)), pid > 0, pid != ownID, !isRunning(pid)
            else {
                return nil
            }
            return name
        }
        ended.forEach { try? FileManager.default.removeItem(at: root.appending(path: $0, directoryHint: .isDirectory)) }
        return ended.count
    }

    /// Whether process `pid` runs, by `kill(pid, 0)`: only `ESRCH` proves it gone, so a process of another user, or one
    /// the call may not signal, counts as running and keeps its folder.
    package static func isRunning(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno != ESRCH
    }
}

/// How a folder's entries are listed: the file system, or a test's counting stand-in.
package struct DirectoryListing: Sendable {
    /// The names of the entries of a folder; none when it cannot be read.
    package let names: @Sendable (URL) -> [String]

    /// A listing through `names`.
    package init(names: @escaping @Sendable (URL) -> [String]) {
        self.names = names
    }

    /// The file system's listing.
    package static let system = DirectoryListing { folder in
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
    }
}
