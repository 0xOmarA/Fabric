import Foundation

/// Files shared by the FabricCrypto unit suites that read the spec checkout or the generated sources.
enum CryptoTestSupport {
    /// The repository root, derived from this file's location.
    static let repositoryRoot = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The nearest `.tools` folder at or above the repository root: in a git worktree under
    /// `<main>/.claude/worktrees/` the main checkout's, because `.tools` is git-ignored.
    static func toolsDirectory() throws -> URL {
        let candidates = sequence(first: repositoryRoot) { current in
            let parent = current.deletingLastPathComponent()
            return parent.path() == current.path() ? nil : parent
        }
        .map { $0.appending(path: ".tools/matrix-spec", directoryHint: .isDirectory) }
        guard let found = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) })
        else {
            throw SupportError.toolsMissing(repositoryRoot.path(percentEncoded: false))
        }
        return found.deletingLastPathComponent()
    }

    /// A new empty scratch folder under the temporary directory.
    static func scratchDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "fabric-crypto-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Failures of the helpers.
    enum SupportError: Error {
        /// No `.tools/matrix-spec` exists at or above this path.
        case toolsMissing(String)
    }
}
