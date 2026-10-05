internal import Foundation
internal import System

/// `flock` on the lock file of a process folder.
///
/// A process holds the lock of its own folder from the moment it claims the folder until it exits; the kernel
/// releases it when the process dies however it dies, so a lock that can be taken marks a folder whose process is
/// gone. The lock binds to the open file description: a second open of the same file conflicts even inside the
/// same process. `flock` and `fcntl` take integers only, and System's `FileDescriptor.open` takes a `FilePath`, so
/// no `unsafe` code is needed.
///
/// Every descriptor is opened close-on-exec (`O_CLOEXEC`) by the `open` call itself. Setting the flag afterwards
/// with `fcntl` would leave a moment in which a thread that spawns a server, a peer or an exit-test child without
/// `POSIX_SPAWN_CLOEXEC_DEFAULT` hands the child a copy, and an inherited copy keeps the lock, and with it the
/// folder, alive for the child's whole life after this process died.
enum ScratchLock {
    /// Creates a new, empty lock file and opens it for locking; refuses a file that already exists.
    static func create(_ url: URL) throws(CreateFailure) -> FileHandle {
        do {
            return try handle(
                FileDescriptor.open(
                    path(of: url), .readWrite, options: [.create, .exclusiveCreate, .closeOnExec],
                    permissions: [.ownerReadWrite, .groupRead, .otherRead]))
        } catch Errno.fileExists {
            throw .exists
        } catch {
            throw .failed(ScratchSystemError(error))
        }
    }

    /// Opens an existing lock file for locking.
    static func open(_ url: URL) throws(OpenFailure) -> FileHandle {
        do {
            return try handle(FileDescriptor.open(path(of: url), .readWrite, options: [.closeOnExec]))
        } catch Errno.noSuchFileOrDirectory {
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

    /// The file handle owning `descriptor`, which closes it when the handle goes away.
    private static func handle(_ descriptor: FileDescriptor) -> FileHandle {
        FileHandle(fileDescriptor: descriptor.rawValue, closeOnDealloc: true)
    }

    /// `url` as a System path.
    private static func path(of url: URL) -> FilePath {
        FilePath(url.path(percentEncoded: false))
    }

    /// Why a lock file could not be created.
    enum CreateFailure: Error {
        /// A file of that name already exists: another claim or a leftover uses the name.
        case exists
        /// Creating failed for another reason.
        case failed(ScratchSystemError)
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
