import Foundation

/// The relay's file calls that take a C string or fill a C structure through a pointer: `open`, `fstat` and `lstat`.
///
/// This is the unsafe island of backbone 1.6 for the relay: no system interface the relay may import opens a file
/// without following its last symbolic link or waiting on a FIFO, or says which device and inode an open descriptor
/// reads. The file holds these three calls and nothing else; `PosixRelayFiles` makes every check on their plain
/// results.
///
/// Safety: the path becomes a C string that lives only for its call, and `fstat` and `lstat` fill a local `stat` that
/// the file copies into plain values.
enum RelayFileCalls {
    /// Opens `path` read-only with `O_NOFOLLOW` (a symbolic link as the last component is refused), `O_NONBLOCK`
    /// (opening a FIFO or a device never waits for a peer or a carrier) and `O_CLOEXEC`.
    static func openWithoutFollowing(_ path: String) -> RelayOpen {
        let descriptor = unsafe Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            return .failed(errno: errno)
        }
        return .opened(descriptor)
    }

    /// What the open `descriptor` reads (`fstat`), or nil when the call fails.
    static func status(of descriptor: Int32) -> RelayFileStatus? {
        var info = Darwin.stat()
        guard unsafe fstat(descriptor, &info) == 0 else {
            return nil
        }
        return RelayFileStatus(info)
    }

    /// What the entry at `path` is, its last symbolic link not followed (`lstat`), or nil when the call fails.
    static func entryStatus(at path: String) -> RelayFileStatus? {
        var info = Darwin.stat()
        guard unsafe lstat(path, &info) == 0 else {
            return nil
        }
        return RelayFileStatus(info)
    }
}
