import Foundation

/// The repository the tests run in: `FABRIC_REPO_ROOT` when the runner sets it, else three folders above this file.
enum DesignRepository {
    /// The repository root.
    static var root: URL {
        if let named = ProcessInfo.processInfo.environment["FABRIC_REPO_ROOT"], !named.isEmpty {
            return URL(filePath: named, directoryHint: .isDirectory)
        }
        return URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
}
