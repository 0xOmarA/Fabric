internal import Foundation

/// `flock` on the lock file of a process folder.
///
/// A process holds the lock of its own folder from the moment it claims the folder until it exits; the kernel
/// releases it when the process dies however it dies, so a lock that can be taken marks a folder whose process is
/// gone. The lock binds to the open file description: a second open of the same file conflicts even inside the
/// same process. `flock` and `fcntl` take integers only, so no `unsafe` code is needed.
enum ScratchLock {
    /// Opens an existing lock file for locking, close-on-exec.
    ///
    /// Close-on-exec keeps the servers, peers and exit-test children a test spawns from inheriting the
    /// descriptor: an inherited copy would keep the lock, and with it the folder, alive for the child's whole
    /// life after this process died.
    static func open(_ url: URL) throws(OpenFailure) -> FileHandle {
        do {
            let handle = try FileHandle(forUpdating: url)
            _ = fcntl(handle.fileDescriptor, F_SETFD, FD_CLOEXEC)
            return handle
        } catch CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile {
            throw .vanished
        } catch {
            throw .failed(ScratchSystemError(error))
        }
    }

    /// Tries to take the exclusive lock without waiting, retrying calls a signal interrupted.
    static func tryLock(_ handle: FileHandle) -> Attempt {
        while flock(handle.fileDescriptor, LOCK_EX | LOCK_NB) != 0 {
            let failure = errno
            switch failure {
            case EINTR: continue
            case EWOULDBLOCK: return .held
            default: return .failed(.posix(failure))
            }
        }
        return .locked
    }

    /// Releases the lock and closes the file; failures are irrelevant because closing the last reference
    /// releases the lock anyway.
    static func release(_ handle: FileHandle) {
        _ = flock(handle.fileDescriptor, LOCK_UN)
        try? handle.close()
    }

    /// Why a lock file could not be opened.
    enum OpenFailure: Error {
        /// The file no longer exists: a sweep or its owner removed it in the meantime.
        case vanished
        /// Opening failed for another reason.
        case failed(ScratchSystemError)
    }

    /// The result of one attempt to take a lock.
    enum Attempt {
        /// This open file now holds the lock.
        case locked
        /// Another open file description holds it: its process is alive.
        case held
        /// `flock` failed for another reason.
        case failed(ScratchSystemError)
    }
}
