package import Foundation

/// Whether a file or folder is there, read the one way every decision about absence uses (EI 1.9, 1.11; CR-W12-30).
///
/// Only `ENOENT` from looking for the path means absent. Any other answer (`EACCES` from a folder without search
/// permission, `ENOTDIR`, an I/O error) means the lookup failed, and a caller that would act on absence (retire a store
/// as missing, undo a creation, record a retired store as unreadable) must not act on it: the file may be there and
/// hold the account's tokens. `FileManager.fileExists` answers false for every one of these failures, so it is never
/// used where absence decides something.
///
/// ```swift
/// switch FilePresence.of(store.paths.store) {
/// case .present: openReaders()
/// case .absent: return .missing
/// case .unknown(let failure): throw failure
/// }
/// ```
package enum FilePresence: Sendable, Equatable {
    /// The path names an existing file or folder.
    case present
    /// Looking for the path answered `ENOENT`.
    case absent
    /// Looking for the path failed otherwise; the failure as the store reports file-system failures (an I/O failure
    /// whose `errno` is logged where it is still known).
    case unknown(StoreFailure)

    /// What looking for `url` finds now: its attributes are read (`lstat`), and the POSIX error behind a failure decides.
    package static func of(_ url: URL) -> FilePresence {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
            return .present
        } catch {
            guard FileSystemCause(error) != .errno(ENOENT) else {
                return .absent
            }
            return .unknown(StoreFailure(FileSystemFailure(.lookUp, error: error)))
        }
    }
}
