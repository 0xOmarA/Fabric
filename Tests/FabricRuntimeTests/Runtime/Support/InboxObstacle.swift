import FabricCore
import Foundation

/// A folder where an account's inbox file goes (CR-W13-163): every open of the inbox then fails as an open of a file
/// that cannot be opened (`io`), while the account store beside it opens and writes as usual, so an owner's start fails
/// after its lease, schema steps and first transaction passed, until the test removes the folder.
struct InboxObstacle {
    /// The inbox file the folder stands in for.
    let inbox: URL

    /// The obstacle of the account whose files are at `paths`.
    init(of paths: AccountPaths) {
        inbox = paths.inbox
    }

    /// Removes the inbox file with its log and index, if they exist, and puts the folder in its place.
    func place() throws {
        let files = FileManager.default
        for suffix in ["", "-wal", "-shm"] {
            let path = inbox.path(percentEncoded: false) + suffix
            if files.fileExists(atPath: path) {
                try files.removeItem(atPath: path)
            }
        }
        try files.createDirectory(at: inbox, withIntermediateDirectories: false)
    }

    /// Removes the folder, so the next open creates the inbox file.
    func remove() throws {
        try FileManager.default.removeItem(at: inbox)
    }
}
