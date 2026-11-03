internal import FabricCore
internal import Foundation
internal import os

/// `flock` on a role or ownership lock file (backbone 3.1, F1, F2).
///
/// The lock binds to the open file description: it holds across `SIGSTOP`, is released by `unlock` or by the
/// death of the process, and a second open of the same file in the same process conflicts with the first.
/// `flock` takes integers only, so no `unsafe` code is needed (backbone 3.2).
///
/// The folder that holds the file is never created here: an account's folder exists from its store's creation
/// until the logout journal moves it to its tombstone (EI 1.11), and a lock taken after that must not bring the
/// folder back. A missing folder, before the file is opened or once the lock is held, is `folderMissing`.
enum LockFile {
    /// Opens (creating the file if needed) and locks `url` exclusively.
    static func lock(_ url: URL, wait: LockWait) -> LockAttempt {
        do throws(FileSystemFailure) {
            guard let handle = try open(url) else {
                return .folderMissing
            }
            return try lock(handle, at: url, wait: wait)
        } catch {
            return .failed(StoreFailure(error))
        }
    }

    /// Opens `url` for reading and writing, creating the file itself (mode 0600) when missing; `nil` when its folder
    /// is not there.
    ///
    /// The file is created with an exclusive create, so a second process creating it at the same moment is not
    /// a failure: whichever creation loses finds the file and opens it. A creation or open that fails while the
    /// folder is absent (it never existed, or it left its place before or between the two calls) is the missing
    /// folder, not a failure of the file.
    static func open(_ url: URL) throws(FileSystemFailure) -> FileHandle? {
        let folder = url.deletingLastPathComponent()
        do {
            try Data().write(to: url, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path(percentEncoded: false))
        } catch CocoaError.fileWriteFileExists {
        } catch {
            guard FilePresence.of(folder) != .absent else {
                return nil
            }
            throw FileSystemFailure(.createFile, error: error)
        }
        do {
            let handle = try FileHandle(forUpdating: url)
            closeOnExec(handle)
            return handle
        } catch {
            guard FilePresence.of(folder) != .absent else {
                return nil
            }
            throw FileSystemFailure(.openFile, error: error)
        }
    }

    /// Takes the exclusive `flock` on `handle`, the open file at `url`, retrying calls interrupted by a signal, and
    /// then checks that `url`'s folder is still there; the handle is closed unless the lock is taken.
    ///
    /// A wait for the lock can outlast the folder: the holder may be the logout journal's wipe, which moves the
    /// folder to its tombstone under the lock (EI 1.11). The lock then taken is the tombstone's, which guards
    /// nothing, so it is given back and the attempt is `folderMissing`.
    static func lock(_ handle: FileHandle, at url: URL, wait: LockWait) throws(FileSystemFailure) -> LockAttempt {
        let path = url.path(percentEncoded: false)
        switch try lock(handle, path: path, wait: wait) {
        case .locked:
            break
        case let attempt:
            return attempt
        }
        switch FilePresence.of(url.deletingLastPathComponent()) {
        case .present:
            return .locked(handle)
        case .absent:
            unlock(handle)
            return .folderMissing
        case .unknown(let failure):
            unlock(handle)
            return .failed(failure)
        }
    }

    /// Takes the exclusive `flock` on `handle`, retrying calls interrupted by a signal; the handle is closed
    /// unless the lock is taken.
    private static func lock(_ handle: FileHandle, path: String, wait: LockWait) throws(FileSystemFailure)
        -> LockAttempt
    {
        let operation =
            switch wait {
            case .immediate: LOCK_EX | LOCK_NB
            case .untilReleased: LOCK_EX
            }
        while flock(handle.fileDescriptor, operation) != 0 {
            let failure = errno
            switch failure {
            case EINTR:
                continue
            case EWOULDBLOCK:
                let record = readRecord(path)
                try? handle.close()
                return .held(record)
            default:
                try? handle.close()
                throw FileSystemFailure(.lock, errno: failure)
            }
        }
        #if DEBUG
            try refuseInAbandonedWorld(handle)
        #endif
        return .locked(handle)
    }

    #if DEBUG
        /// Gives back a lock the calling task just took when its crash world was abandoned (an in-process rig member
        /// standing for a process that died, `CrashScope.abandon()`): a dead process takes no lock, so its late
        /// attempts (a retry, a wait for a holder that let go after the death) never fence anyone or bump a generation.
        /// Fails with `ENOLCK`, the lock unlocked and closed; nothing for a live world or a task outside every world.
        private static func refuseInAbandonedWorld(_ handle: FileHandle) throws(FileSystemFailure) {
            guard CrashPoints.scope?.life == .abandoned else {
                return
            }
            unlock(handle)
            throw FileSystemFailure(.lock, errno: ENOLCK)
        }
    #endif

    /// Marks `handle`'s descriptor close-on-exec, so a process Fabric spawns while the lock is held never carries
    /// a reference to the lock's open file description past its own exec.
    ///
    /// `unlock` already releases the lock whoever else references the file, but a process that crashes never
    /// reaches `unlock`: then only the kernel's close at death releases it, and an inherited reference would keep
    /// the lock alive for the child's whole life. A failure is logged; `unlock` still covers every orderly release.
    private static func closeOnExec(_ handle: FileHandle) {
        if fcntl(handle.fileDescriptor, F_SETFD, FD_CLOEXEC) != 0 {
            let failure = errno
            Log.ownership.error("could not mark a lock file close-on-exec: errno \(failure, privacy: .public)")
        }
    }

    /// Unlocks `handle` and closes it; every release of a held lock goes through here (backbone 3.2, F1).
    ///
    /// Closing alone releases a `flock` only when the last reference to the open file description goes away, and
    /// a process this one spawns while the file is open holds such a reference: `posix_spawn` copies the
    /// descriptor table before the new image drops the descriptors it does not inherit, and a child that keeps
    /// the descriptor holds it until it exits. The explicit unlock acts on the open file description itself, so
    /// the next owner can take the lock as soon as this returns, whoever else still references the file. A
    /// failed unlock is logged; the close still releases the lock once no other reference remains.
    static func unlock(_ handle: FileHandle) {
        if flock(handle.fileDescriptor, LOCK_UN) != 0 {
            let failure = errno
            Log.ownership.error("could not unlock a lock file: errno \(failure, privacy: .public)")
        }
        try? handle.close()
    }

    /// Replaces the file's content with the holder record; a failure is logged and leaves the record unreadable,
    /// which only diagnostics read.
    static func writeRecord(_ identity: HolderIdentity, to handle: FileHandle) {
        do {
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: Data(identity.encoded.utf8))
        } catch {
            Log.ownership.error("could not write the holder record: \(error.localizedDescription, privacy: .private)")
        }
    }

    /// The holder record in the file at `path`.
    static func readRecord(_ path: String) -> HolderRecord {
        guard let data = FileManager.default.contents(atPath: path),
            let identity = HolderIdentity(encoded: String(decoding: data, as: UTF8.self))
        else {
            return .unreadable
        }
        return .recorded(identity)
    }
}

/// The result of one attempt to lock a file.
enum LockAttempt {
    /// The lock is held through this open file.
    case locked(FileHandle)
    /// Another open file description holds the lock.
    case held(HolderRecord)
    /// The file's folder is not there (any more): nothing was created and no lock is held.
    case folderMissing
    /// The file could not be opened or locked.
    case failed(StoreFailure)
}
