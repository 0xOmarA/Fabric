package import AppKit
package import Foundation
package import FabricUI
internal import FabricCore
internal import os

/// Save to File… of the recovery key (DESIGN 3.14): the key is treated as saved only once the file holds it on disk.
/// The file is the person's own, in the place they chose, to copy where they keep it: it carries no data protection
/// class, which would refuse the write, the flush or the read back while the Mac's screen is locked and leave no file.
/// The text is written atomically (a temporary file renamed over the target), then the file
/// is flushed to the disk itself (`F_FULLFSYNC`; plain `fsync` leaves it in the drive's cache, where a
/// power cut loses it), then the file is read back and must equal what was written. Any step that fails is a failure
/// the page says, never only a log line.
///
/// ```swift
/// do throws(RecoveryKeyFileFailure) { try RecoveryKeyFile.write(key, to: url) } catch { say(error) }
/// ```
package enum RecoveryKeyFile {
    /// The name the save panel suggests.
    package static let suggestedName = "Fabric Recovery Key.txt"

    /// Asks `chooser` for a destination on `window`, writes `key` there and tells `ended` how it went: saved only once
    /// the file holds the key on disk (first run and Settings alike).
    @MainActor
    package static func save(
        _ key: String, with chooser: any FileChoosing, on window: NSWindow?, ended: @escaping @MainActor (RecoveryKeySave) -> Void
    ) {
        chooser.chooseExportDestination(suggestedName: suggestedName, on: window) { url in
            guard let url else {
                ended(.cancelled)
                return
            }
            do throws(RecoveryKeyFileFailure) {
                try write(key, to: url)
                ended(.saved(url.lastPathComponent))
            } catch {
                Log.ui.error("the recovery key file could not be saved: \(cases: error)")
                ended(.failed(url.lastPathComponent))
            }
        }
    }

    /// Writes `key` and a line break to `url`, flushes it to disk and reads it back.
    package static func write(_ key: String, to url: URL) throws(RecoveryKeyFileFailure) {
        let data = Data((key + "\n").utf8)
        do {
            try data.write(to: url, options: [.atomic])
        } catch {
            throw .notWritten
        }
        guard flush(url) else {
            throw .notFlushed
        }
        // The rename that put the file in place is folder metadata: F_FULLFSYNC on the file flushes the drive's cache,
        // and the folder is flushed too where it can be opened.
        _ = flush(url.deletingLastPathComponent())
        guard let read = try? Data(contentsOf: url), read == data else {
            throw .readBackDiffers
        }
    }

    /// Flushes the file or folder at `url` to the disk; false when it cannot be opened or flushed.
    private static func flush(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return false
        }
        defer { try? handle.close() }
        // A file system without F_FULLFSYNC (some network volumes) answers ENOTSUP; fsync is then the most it offers.
        return fcntl(handle.fileDescriptor, F_FULLFSYNC) == 0 || fsync(handle.fileDescriptor) == 0
    }
}

/// Why the recovery key file is not known to hold the key.
package enum RecoveryKeyFileFailure: Error, Equatable {
    /// The file could not be written (no permission, disk full, the folder gone).
    case notWritten
    /// It was written but could not be flushed to the disk.
    case notFlushed
    /// What reads back is not what was written.
    case readBackDiffers
}
