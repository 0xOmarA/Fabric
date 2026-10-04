internal import FabricCore
internal import Foundation
internal import os

/// `flock` on a role or ownership lock file (backbone 3.1, F1, F2).
///
/// The lock binds to the open file description: it holds across `SIGSTOP`, is released by `unlock` or by the
/// death of the process, and a second open of the same file in the same process conflicts with the first.
/// `flock` takes integers only, so no `unsafe` code is needed (backbone 3.2).
enum LockFile {
    /// Opens (creating if needed) and locks `url` exclusively.
    static func lock(_ url: URL, wait: LockWait) -> LockAttempt {
        do throws(FileSystemFailure) {
            return try lock(open(url), path: url.path(percentEncoded: false), wait: wait)
        } catch {
            return .failed(StoreFailure(error))
        }
    }

    /// Opens `url` for reading and writing, creating its folder and the file itself (mode 0600) when missing.
    ///
    /// The file is created with an exclusive create, so a second process creating it at the same moment is not
    /// a failure: whichever creation loses finds the file and opens it.
    private static func open(_ url: URL) throws(FileSystemFailure) -> FileHandle {
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            throw FileSystemFailure(.createDirectory, error: error)
        }
        do {
            try Data().write(to: url, options: .withoutOverwriting)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path(percentEncoded: false))
        } catch CocoaError.fileWriteFileExists {
        } catch {
            throw FileSystemFailure(.createFile, error: error)
        }
        do {
            let handle = try FileHandle(forUpdating: url)
            closeOnExec(handle)
            return handle
        } catch {
            throw FileSystemFailure(.openFile, error: error)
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
        return .locked(handle)
    }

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
    /// The file could not be opened or locked.
    case failed(StoreFailure)
}
