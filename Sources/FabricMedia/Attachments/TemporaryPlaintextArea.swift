internal import FabricAPI
package import FabricCore
package import FabricProtocol
package import Foundation
internal import Synchronization

/// `TMPDIR/Fabric/<pid>/`: the only place decrypted attachment bytes are ever written (ES 1.5.6, 1.5.7).
///
/// The folder is `0700` and every file in it `0600` with a random name. Files are deleted when their consumer
/// closes them (`TemporaryPlaintext.close()`: a viewer window closing, a decode or a save ending), and every file one
/// area made that is still there when its account's media close (sign-out, removal, the app's quit) by `removeAll()`,
/// which the area's ledger makes possible: every copy of an area shares it, and it knows each file `create()` made and
/// no consumer has closed yet. The folder itself stays, since one process holds the areas of several accounts (and a
/// test process those of many compositions) in it, and the upload plaintext of the send pipeline lives there too.
/// Folders of processes that no longer run are deleted when a process runtime starts (FabricSync's
/// `TemporaryPlaintextRoot.sweepEnded`, over the same root and names), so a crash or a kill leaves plaintext behind
/// only until the next launch. Nothing under `accounts/` or the media cache ever holds plaintext of an
/// encrypted room (attack R2-NOTIFICATIONS-17).
///
/// ```swift
/// let area = TemporaryPlaintextArea.current
/// let file = try area.create()
/// defer { file.close() }
/// ```
package struct TemporaryPlaintextArea: Sendable, Equatable {
    /// The folder of this process, `<root>/Fabric/<pid>/` (`PlaintextFolders`).
    package let directory: URL
    /// The layout the folder belongs to, inside the temporary folder.
    let folders: PlaintextFolders
    /// The process the folder is of.
    let processID: Int32
    /// The files this area made that are still open, shared by every copy of the area.
    private let ledger = PlaintextLedger()

    /// The area of this process in the user's temporary folder.
    package static var current: TemporaryPlaintextArea {
        TemporaryPlaintextArea(root: FileManager.default.temporaryDirectory, processID: ProcessInfo.processInfo.processIdentifier)
    }

    /// The area of process `processID` under `root` (tests pass a scratch root), listing folders through `listing`.
    package init(root: URL, processID: Int32, listing: DirectoryListing = .system) {
        folders = PlaintextFolders(root: root, listing: listing)
        self.processID = processID
        directory = folders.process(processID)
    }

    /// A new empty `0600` file with a random name, in a `0700` folder.
    package func create() throws(MediaStorageFailure) -> TemporaryPlaintext {
        do {
            try folders.ensureProcessFolder(processID)
        } catch {
            throw MediaStorageFailure(fileError: error)
        }
        let url = directory.appending(path: RandomName.make(), directoryHint: .notDirectory)
        ledger.add(url)
        guard FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil, attributes: [.posixPermissions: 0o600])
        else {
            ledger.remove(url)
            throw MediaStorageFailure.probe(directory)
        }
        return TemporaryPlaintext(url: url, ledger: ledger)
    }

    /// A new `0600` name in the folder for the bytes of `source`: a hard link, so the file outlives a deletion of `source`
    /// (the cache evicting the entry a viewer reads), or a copy when `source` is on another volume. The consumer closes it.
    package func link(_ source: URL) throws(MediaStorageFailure) -> TemporaryPlaintext {
        do {
            try folders.ensureProcessFolder(processID)
        } catch {
            throw MediaStorageFailure(fileError: error)
        }
        let url = directory.appending(path: RandomName.make(), directoryHint: .notDirectory)
        ledger.add(url)
        do {
            do {
                try FileManager.default.linkItem(at: source, to: url)
            } catch {
                try FileManager.default.copyItem(at: source, to: url)
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path(percentEncoded: false))
        } catch {
            try? FileManager.default.removeItem(at: url)
            ledger.remove(url)
            throw MediaStorageFailure(fileError: error)
        }
        return TemporaryPlaintext(url: url, ledger: ledger)
    }

    /// A new empty `0600` file named `name` (a safe leaf name), alone in a new `0700` folder of a random name, so a viewer,
    /// Open With or a share reads it under its own name and type and two opens of one name never meet. Closing it deletes
    /// the folder with the file.
    package func createNamed(_ name: SafeFileName) throws(MediaStorageFailure) -> TemporaryPlaintext {
        do {
            try folders.ensureProcessFolder(processID)
        } catch {
            throw MediaStorageFailure(fileError: error)
        }
        let folder = directory.appending(path: RandomName.make(), directoryHint: .isDirectory)
        ledger.add(folder)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch {
            ledger.remove(folder)
            throw MediaStorageFailure.probe(directory)
        }
        let url = folder.appending(path: name.value, directoryHint: .notDirectory)
        guard FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil, attributes: [.posixPermissions: 0o600])
        else {
            try? FileManager.default.removeItem(at: folder)
            ledger.remove(folder)
            throw MediaStorageFailure.probe(directory)
        }
        return TemporaryPlaintext(url: url, removing: folder, ledger: ledger)
    }

    /// Deletes every file this area made that is still there, whoever holds it (its account's media close: sign-out,
    /// removal, the app's quit), and a file a consumer derived from one by adding an extension (`LocationExport`'s
    /// output); returns how many it deleted. A window still showing one shows a file that is gone, which only happens as
    /// it closes too.
    @discardableResult
    package func removeAll() -> Int {
        let files = ledger.takeAll()
        var removed = 0
        for file in files {
            let name = file.lastPathComponent
            let derived = folders.listing.names(directory).filter { $0.hasPrefix(name + ".") }
            for url in [file] + derived.map({ directory.appending(path: $0, directoryHint: .notDirectory) }) {
                if (try? FileManager.default.removeItem(at: url)) != nil {
                    removed += 1
                }
            }
            // A file still there stays followed, so a later close of the account's media tries it again.
            if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
                ledger.add(file)
            }
        }
        return removed
    }

    /// The files this area made that no consumer has closed yet.
    package var openFiles: [URL] {
        ledger.files
    }

    /// Two areas are the same folder of the same root.
    package static func == (lhs: TemporaryPlaintextArea, rhs: TemporaryPlaintextArea) -> Bool {
        lhs.directory == rhs.directory
    }

    /// Deletes the folders in `Fabric/` of processes that no longer run (the launch sweep), listing that folder only,
    /// never the temporary folder itself; returns how many it deleted.
    @discardableResult
    package func sweepStale() -> Int {
        folders.sweepEnded()
    }
}

/// One plaintext file in the temporary area; its consumer deletes it with `close()`.
package struct TemporaryPlaintext: Sendable, Hashable {
    /// The file.
    package let url: URL
    /// The area's ledger, which forgets the file once it is closed; none for a file the area did not make.
    private let ledger: PlaintextLedger?
    /// What closing deletes: the file, or the folder a named file is alone in.
    private let removal: URL

    /// A file at `url` that no area's ledger follows (a file a consumer derived from one the area made).
    package init(url: URL) {
        self.url = url
        removal = url
        ledger = nil
    }

    /// A file at `url` that `ledger` follows until it is closed.
    init(url: URL, ledger: PlaintextLedger) {
        self.url = url
        removal = url
        self.ledger = ledger
    }

    /// A file at `url` alone in `folder`, which `ledger` follows until it is closed.
    init(url: URL, removing folder: URL, ledger: PlaintextLedger) {
        self.url = url
        removal = folder
        self.ledger = ledger
    }

    /// Deletes the file (and the folder a named file is alone in). One whose delete failed stays in its area's ledger,
    /// so its account's media close (sign-out, removal, the app's quit) deletes it, rather than only the next launch's
    /// sweep.
    package func close() {
        try? FileManager.default.removeItem(at: removal)
        guard !FileManager.default.fileExists(atPath: removal.path(percentEncoded: false)) else {
            Log.media.error("a decrypted file could not be deleted: it is deleted again when its account's media close")
            return
        }
        ledger?.remove(removal)
    }

    /// Two files are the same path.
    package static func == (lhs: TemporaryPlaintext, rhs: TemporaryPlaintext) -> Bool {
        lhs.url == rhs.url
    }

    /// Hashed by path.
    package func hash(into hasher: inout Hasher) {
        hasher.combine(url)
    }
}

/// The files of one temporary area that no consumer has closed yet (`TemporaryPlaintextArea.removeAll()`).
final class PlaintextLedger: Sendable {
    /// The open files.
    private let state = Mutex<Set<URL>>([])

    /// Nothing open.
    init() {}

    /// Follows `url`.
    func add(_ url: URL) {
        state.withLock { _ = $0.insert(url) }
    }

    /// Forgets `url`, closed.
    func remove(_ url: URL) {
        state.withLock { _ = $0.remove(url) }
    }

    /// Every file followed, forgetting them all.
    func takeAll() -> [URL] {
        state.withLock { files in
            defer { files = [] }
            return Array(files)
        }
    }

    /// Every file followed.
    var files: [URL] {
        state.withLock { Array($0) }
    }
}

