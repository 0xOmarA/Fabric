import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import Foundation
import Testing

/// One `health_notice` row: the problem last shown and its `shown` code (1 shown, 2 withdrawn, 3 set aside).
struct NoticeRow: Sendable, Equatable {
    /// The problem code.
    let problem: String
    /// The `shown` code.
    let shown: Int64
}

extension SystemHost {
}

extension CenterEntry {
    /// Whether this entry adds or removes `identifier`.
    func concerns(_ identifier: NotificationIdentifier) -> Bool {
        switch self {
        case .add(let request, _, _): request.identifier == identifier
        case .remove(let identifiers, _): identifiers.contains(identifier)
        case .dismiss, .authorization, .request: false
        }
    }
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
