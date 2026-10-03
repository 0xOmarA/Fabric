internal import FabricTestDoubles
package import Foundation

/// A scratch folder for one scenario's stores and files, removed by its teardown.
///
/// Scenarios that seed stores must not leave gigabytes in the temporary folder between runs, and must not
/// collide when `scripts/bench.sh` runs several processes: the root carries a random name, and every
/// `freshFolder()` is a new subfolder of it.
package struct BenchWorkspace: Sendable {
    /// The folder everything goes under.
    package let root: URL

    /// A workspace with a new random root; nothing exists on disk until `create()`.
    package init() {
        root = FileManager.default.temporaryDirectory
            .appending(path: "fabric-bench-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    /// Creates the root folder.
    package func create() throws(BenchFailure) {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            throw .preparation(.workspaceUnavailable(root, SystemFailure(error)))
        }
    }

    /// A path for a new, not yet existing folder inside the root.
    package func freshFolder() -> URL {
        root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    }

    /// Removes the root and everything under it; a root that is already gone is fine.
    package func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}
