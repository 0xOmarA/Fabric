internal import Foundation

/// The probe's stand-in for `app.lock` (backbone 3.3, PN 1.13): the first UI-role instance holds an exclusive
/// `flock` on `ui.lock` in the results folder; a later instance that cannot take it is an activator.
struct InterfaceLock {
    /// The open lock file; the kernel releases the lock when the process ends, however it ends, and the role keeps
    /// it alive for as long as it runs.
    let handle: FileHandle

    /// Tries to take the lock without waiting.
    static func acquire(in folder: URL) -> InterfaceLockOutcome {
        let url = folder.appending(path: "ui.lock")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: url.path()) {
                try Data().write(to: url)
            }
            let handle = try FileHandle(forUpdating: url)
            /* Children never inherit the lock, so it ends with this process even after a crash. */
            _ = fcntl(handle.fileDescriptor, F_SETFD, FD_CLOEXEC)
            guard flock(handle.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else {
                try handle.close()
                return .heldByAnother
            }
            return .held(InterfaceLock(handle: handle))
        } catch {
            return .unavailable(String(describing: error))
        }
    }
}

/// The outcome of `InterfaceLock.acquire`.
enum InterfaceLockOutcome {
    /// This process holds the lock and is the UI role.
    case held(InterfaceLock)
    /// Another UI-role instance holds it; this process is an activator.
    case heldByAnother
    /// The lock file could not be opened; the reason is kept for the log.
    case unavailable(String)
}
