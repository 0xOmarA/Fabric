import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import Foundation
import Testing

extension CenterEntry {
}

/// Byte damage of a closed SQLite database and its write-ahead log.
enum StoreFiles {
    /// The ranges flipped: the header and the second page, so the main file is no database and the log's frames
    /// cannot stand in for it.
    static let ranges = [0..<100, 4_096..<4_196]

    /// Flips `ranges` of each of `names` that exists in `directory`; flipping twice restores the bytes.
    static func flip(_ names: [String], in directory: URL) throws {
        for name in names {
            let file = directory.appending(path: name, directoryHint: .notDirectory)
            if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
                try RootFiles.flipBytes(of: file, in: ranges)
            }
        }
    }
}
