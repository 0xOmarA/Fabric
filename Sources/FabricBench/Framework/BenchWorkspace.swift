internal import FabricTestDoubles
internal import FabricTestScratch
package import Foundation
internal import Synchronization

/// A scratch folder for one scenario's stores and files, removed by its teardown.
///
/// Scenarios that seed stores must not leave gigabytes behind between runs, and must not collide when
/// `scripts/bench.sh` runs several processes: `create()` takes a new folder in the scratch scope `BenchRunner`
/// opens around each scenario (FabricTestScratch, inside the repository), and every `freshFolder()` is a new
/// subfolder of it. The scope deletes the folder even when `prepare` fails before `teardown` could run.
package final class BenchWorkspace: Sendable {
    /// Whether the folder exists yet.
    private let state = Mutex(WorkspaceState.notCreated)

    /// A workspace; nothing exists on disk until `create()`.
    package init() {}

    /// Creates the root folder inside the enclosing scratch scope.
    package func create() throws(BenchFailure) {
        do {
            let root = try TestScratch.newFolder(named: "bench-workspace")
            state.withLock { $0 = .created(root) }
        } catch {
            throw .preparation(.scratchUnavailable(error))
        }
    }

    /// A path for a new, not yet existing folder inside the root.
    package func freshFolder() throws(BenchFailure) -> URL {
        switch state.withLock({ $0 }) {
        case .notCreated, .removed: throw .iteration(.scratchUnavailable(.outsideScope))
        case .created(let root): return root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        }
    }

    /// Removes the root and everything under it; a root that is already gone is fine.
    package func remove() {
        let removed = state.withLock { current -> URL? in
            defer { current = .removed }
            guard case .created(let root) = current else {
                return nil
            }
            return root
        }
        if let removed {
            try? FileManager.default.removeItem(at: removed)
        }
    }
}

/// The life of a workspace's folder.
private enum WorkspaceState: Sendable {
    /// `create()` has not run.
    case notCreated
    /// The folder exists.
    case created(URL)
    /// `remove()` deleted it.
    case removed
}
