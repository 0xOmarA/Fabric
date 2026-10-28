internal import FabricCore
internal import Foundation
internal import os

/// A failed file-system call that FabricStore makes itself, outside SQLite: creating the account and spill
/// folders, marking `accounts/` excluded from backup, creating, opening and locking a lock file, renaming a
/// store into place or a damaged file aside, and copying a store template.
///
/// It exists so these failures reach `StoreFailure` through one mapping with the same policy SQLite's own I/O
/// failures get (backbone 5.2): the POSIX error is read from the thrown error rather than guessed, `ENOSPC`
/// becomes `diskFull`, and every other error becomes `io` with the SQLite extended code of the matching VFS
/// operation, never with a raw `errno` that could collide with a SQLite code (`EACCES` is 13, as is
/// `SQLITE_FULL`). Call sites build one with `FileSystemFailure(.createDirectory, error: error)` inside the
/// `catch` of the Foundation call and throw `StoreFailure(failure)`.
struct FileSystemFailure: Error, Sendable, Equatable {
    /// The operation that failed; it chooses the extended code of a non-`ENOSPC` failure.
    let operation: FileOperation
    /// The POSIX error behind the failure, when Foundation reported one.
    let cause: FileSystemCause

    /// The failure of `operation` that Foundation reported as `error`.
    init(_ operation: FileOperation, error: any Error) {
        self.operation = operation
        self.cause = FileSystemCause(error)
    }

    /// The failure of `operation`, a direct system call that set `errno` to `code`.
    init(_ operation: FileOperation, errno code: Int32) {
        self.operation = operation
        self.cause = .errno(code)
    }
}

extension StoreFailure {
    /// The one mapping from a file-system failure to a `StoreFailure`, beside the SQLite mapping in
    /// `SQLiteFailureMapping.swift`.
    ///
    /// `ENOSPC` is `diskFull`, as backbone 5.2 defines it. Anything else is `io` with the operation's SQLite
    /// extended code, so its policy (retry, then `StorageHealth.ioFailure`) is the one SQLite's I/O failures
    /// get; the `errno` itself is logged here, the only place it is still known.
    init(_ failure: FileSystemFailure) {
        switch failure.cause {
        case .errno(ENOSPC):
            self = .diskFull
        case .errno, .unreported:
            let operation = failure.operation.rawValue
            let cause = failure.cause.description
            Log.store.error("file operation \(operation, privacy: .public) failed: \(cause, privacy: .public)")
            self = .io(code: failure.operation.sqliteExtendedCode)
        }
    }
}

/// The file-system operations FabricStore performs outside SQLite, named for logs and for their extended code.
enum FileOperation: String, Sendable, Equatable {
    /// Creating a folder that holds a store, a lock file or the spill files.
    case createDirectory
    /// Setting `isExcludedFromBackup` on `accounts/` (backbone 3.1).
    case excludeFromBackup
    /// Creating an empty lock file with mode 0600.
    case createFile
    /// Opening a lock file for reading and writing.
    case openFile
    /// `flock` on an open lock file.
    case lock
    /// Moving a store into place or a damaged file aside.
    case rename
    /// Copying a store template into place (`AccountStoreFile.adopt`, test support only).
    case copy
    /// Looking for a file or folder (`lstat`) where only `ENOENT` means absent (`FilePresence`).
    case lookUp

    /// The SQLite extended code SQLite's own VFS reports for the same kind of failure, so `io(code:)` always
    /// holds a genuine SQLite code: writes to a directory or its entries are `SQLITE_IOERR_WRITE` (778), an
    /// open is `SQLITE_CANTOPEN` (14), a lock is `SQLITE_IOERR_LOCK` (3850) and a lookup is `SQLITE_IOERR_ACCESS`
    /// (3338), the code of SQLite's own existence check.
    var sqliteExtendedCode: Int32 {
        switch self {
        case .createDirectory, .excludeFromBackup, .createFile, .rename, .copy: 778
        case .openFile: 14
        case .lock: 3850
        case .lookUp: 3338
        }
    }
}

/// The POSIX error behind a file-system failure.
enum FileSystemCause: Sendable, Equatable, CustomStringConvertible {
    /// The `errno` value of the failed system call.
    case errno(Int32)
    /// Foundation reported no POSIX error, only an error of its own.
    case unreported

    /// The cause of a Foundation error: its own POSIX code, the POSIX code of the error it wraps (Foundation's
    /// file errors are `NSCocoaErrorDomain` errors carrying the POSIX error under `NSUnderlyingErrorKey`), or
    /// `ENOSPC` for `CocoaError.fileWriteOutOfSpace` when no POSIX error is attached.
    init(_ error: any Error) {
        let reported = error as NSError
        switch (reported.domain, reported.userInfo[NSUnderlyingErrorKey]) {
        case (NSPOSIXErrorDomain, _):
            self = Int32(exactly: reported.code).map(FileSystemCause.errno) ?? .unreported
        case (_, let underlying as any Error):
            self.init(underlying)
        case (NSCocoaErrorDomain, _) where reported.code == CocoaError.fileWriteOutOfSpace.rawValue:
            self = .errno(ENOSPC)
        case (_, _):
            self = .unreported
        }
    }

    /// `errno 28` or `no POSIX error`; numbers only, so it logs `.public`.
    var description: String {
        switch self {
        case .errno(let code): "errno \(code)"
        case .unreported: "no POSIX error"
        }
    }
}
