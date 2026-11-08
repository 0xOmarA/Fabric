package import Foundation
internal import os

/// A folder inside an account directory `accounts/<AccountKey>/` (backbone 3.1) that the code writing into it creates
/// when it is missing: `staging/`, `staging/spill/`, `staging/profile-photo/`.
///
/// Only the store's creation makes the account directory. The logout journal's wipe moves it away (EI 1.11), and
/// `CreationRecovery` removes the directory of a creation that never committed (EI 1.9). A writer can still finish
/// after the wipe: a picture Settings stages, a file the composer prepares, a response body. `create()` therefore
/// makes the folder and the missing folders above it one level at a time, each without its parent, and never the
/// account directory itself. Once the wipe moved the directory away, the next level fails with `ENOENT`, even when
/// the move lands between two levels, so a late writer cannot bring a retired account directory back (CR-W13-71).
/// Code that writes under `accounts/<AccountKey>/` creates its folders only through this type (a `/sync` body through
/// the `SpillPlan` that carries one); lint L30 refuses every other folder creation in the production targets outside
/// the store's creation and the places that create folders elsewhere. The account's cache directory
/// `<caches>/<AccountKey>/` is used the same way: only an acquisition makes it, and the media cache makes `media/` in it
/// through this type (`AccountPaths.mediaFolder`, CR-W13-116).
///
/// ```swift
/// let photos = paths.account(key).stagingFolder.appending("profile-photo")
/// try photos.create(.userOnly)           // accountDirectoryMissing after the wipe, with nothing created
/// try Data(bytes).write(to: photos.url.appending(path: name))
/// ```
package struct AccountFolder: Sendable, Hashable {
    /// The account directory, which `create(_:)` never makes.
    package let accountDirectory: URL
    /// The folder names from the account directory down to the folder, outermost first.
    private let names: [String]

    /// The folder `names` below `accountDirectory`, outermost first.
    package init(_ names: [String], in accountDirectory: URL) {
        self.accountDirectory = accountDirectory
        self.names = names
    }

    /// The folder.
    package var url: URL {
        names.reduce(accountDirectory) { folder, name in folder.appending(path: name, directoryHint: .isDirectory) }
    }

    /// The folder `name` inside this one.
    package func appending(_ name: String) -> AccountFolder {
        AccountFolder(names + [name], in: accountDirectory)
    }

    /// Creates the folder and every missing folder between it and the account directory with `access`, outermost first
    /// and each without its parent; a folder already there is kept as it is.
    package func create(_ access: FolderAccess) throws(AccountFolderFailure) {
        var folder = accountDirectory
        for name in names {
            folder = folder.appending(path: name, directoryHint: .isDirectory)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: access.attributes)
            } catch {
                switch LevelFailure(error) {
                case .exists:
                    continue
                case .parentMissing:
                    throw .accountDirectoryMissing
                case .diskFull:
                    throw .diskFull
                case .other:
                    Log.store.error("an account folder could not be created: \(String(describing: error), privacy: .public)")
                    throw .refused
                }
            }
        }
    }
}

/// Who may open a folder `AccountFolder.create(_:)` makes.
package enum FolderAccess: Sendable, Equatable {
    /// The permissions the process's `umask` gives.
    case standard
    /// Only the user (`0700`).
    case userOnly

    /// The attributes the folder is created with.
    fileprivate var attributes: [FileAttributeKey: Any] {
        switch self {
        case .standard: [:]
        case .userOnly: [.posixPermissions: 0o700]
        }
    }
}

/// What a failed creation of one folder level means, read from the POSIX error behind Foundation's error (its own, the
/// one it wraps under `NSUnderlyingErrorKey`, or the one its Cocoa code names).
private enum LevelFailure {
    /// `EEXIST`: the folder is already there.
    case exists
    /// `ENOENT`: the folder that should hold it is not there.
    case parentMissing
    /// `ENOSPC`.
    case diskFull
    /// Anything else.
    case other

    /// The meaning of `error`, thrown by `FileManager.createDirectory`.
    init(_ error: any Error) {
        let reported = error as NSError
        let underlying = reported.userInfo[NSUnderlyingErrorKey] as? NSError
        let posix = [reported, underlying].compactMap { $0 }.first { $0.domain == NSPOSIXErrorDomain }
        switch (posix.map { Int32(clamping: $0.code) }, reported.domain, reported.code) {
        case (EEXIST?, _, _), (.none, NSCocoaErrorDomain, CocoaError.fileWriteFileExists.rawValue): self = .exists
        case (ENOENT?, _, _), (.none, NSCocoaErrorDomain, CocoaError.fileNoSuchFile.rawValue): self = .parentMissing
        case (ENOSPC?, _, _), (.none, NSCocoaErrorDomain, CocoaError.fileWriteOutOfSpace.rawValue): self = .diskFull
        case (_, _, _): self = .other
        }
    }
}

/// Why an account folder could not be created.
package enum AccountFolderFailure: Error, Sendable, Equatable {
    /// The account directory is not at its path: it was never created, or the logout journal's wipe moved it away
    /// before or while the folders were made. Nothing was created.
    case accountDirectoryMissing
    /// The disk is full (`ENOSPC`).
    case diskFull
    /// The file system refused a folder for another reason, which was logged.
    case refused
}
