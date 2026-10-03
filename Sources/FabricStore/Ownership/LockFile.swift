internal import FabricCore
internal import Foundation
internal import os

/// `flock` on a role or ownership lock file (backbone 3.1, F1, F2).
///
/// The lock binds to the open file description: it holds across `SIGSTOP`, is released by closing the
/// descriptor or by the death of the process, and a second open of the same file in the same process
/// conflicts with the first. `flock` takes integers only, so no `unsafe` code is needed (backbone 3.2).
enum LockFile {
    /// Opens (creating if needed) and locks `url` exclusively.
    static func lock(_ url: URL, wait: LockWait) -> LockAttempt {
        let manager = FileManager.default
        let path = url.path(percentEncoded: false)
        do {
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            return .failed(.io(code: Int32(EACCES)))
        }
        if !manager.fileExists(atPath: path) {
            _ = manager.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = FileHandle(forUpdatingAtPath: path) else {
            return .failed(.io(code: Int32(ENOENT)))
        }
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
                return .failed(.io(code: failure))
            }
        }
        return .locked(handle)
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
