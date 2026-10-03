package import Foundation

/// Where the harness finds its third-party counterparts and where it keeps what a run produces.
///
/// `scripts/test.sh` exports `FABRIC_REPO_ROOT`, `FABRIC_TUWUNEL`, `FABRIC_PYTHON`, `FABRIC_RUN_DIR` and
/// `FABRIC_MAX_SERVERS` (ES 1.13.6). Without them (a test started from Xcode or `swift test` directly) every
/// value is derived: the repository root from this file's location, and `.tools` from the nearest ancestor of
/// the repository that holds one, so a git worktree under the main checkout finds the main checkout's tools.
package struct HarnessEnvironment: Sendable, Equatable {
    /// The repository root (the folder holding `Package.swift`).
    package let repositoryRoot: URL
    /// The `.tools` folder: binaries, the Python environment, run folders, the Matrix spec.
    package let toolsDirectory: URL
    /// The tuwunel executable.
    package let tuwunel: URL
    /// The Python interpreter of the test environment (nio, aiohttp, aiortc, jsonschema).
    package let python: URL
    /// The Matrix specification checkout (`data/api/client-server/*.yaml` inside).
    package let specDirectory: URL
    /// The folder of this run; instance and template folders live below it.
    package let runDirectory: URL
    /// How many tuwunel instances may run at once in this process.
    package let maximumServers: Int

    /// The environment of the running process.
    package static let current = HarnessEnvironment(variables: ProcessInfo.processInfo.environment)

    /// The folder of the Python counterparts, `Tests/Peers`.
    package var peersDirectory: URL {
        repositoryRoot.appending(path: "Tests/Peers", directoryHint: .isDirectory)
    }

    /// The default number of servers when `FABRIC_MAX_SERVERS` is absent.
    package static let defaultMaximumServers = 8

    /// Resolves the environment from `variables`; `sourceFile` anchors the repository root when
    /// `FABRIC_REPO_ROOT` is absent.
    package init(variables: [String: String], sourceFile: String = #filePath) {
        let root =
            variables["FABRIC_REPO_ROOT"].map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? URL(filePath: sourceFile)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let tools = Self.toolsDirectory(near: root)
        repositoryRoot = root
        toolsDirectory = tools
        tuwunel = variables["FABRIC_TUWUNEL"].map { URL(filePath: $0) } ?? tools.appending(path: "bin/tuwunel")
        python = variables["FABRIC_PYTHON"].map { URL(filePath: $0) } ?? tools.appending(path: "venv/bin/python")
        specDirectory = tools.appending(path: "matrix-spec/data", directoryHint: .isDirectory)
        runDirectory =
            variables["FABRIC_RUN_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? tools.appending(
                path: "run/harness-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString.prefix(8))",
                directoryHint: .isDirectory)
        maximumServers = variables["FABRIC_MAX_SERVERS"].flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil } ?? Self.defaultMaximumServers
    }

    /// What `FABRIC_KEEP_RUN_DIRS` asks for: `.keep` when it is `1`, so instance folders stay after their tests,
    /// otherwise `.discard`.
    package static var runDirectoryRetention: DirectoryRetention {
        ProcessInfo.processInfo.environment["FABRIC_KEEP_RUN_DIRS"] == "1" ? .keep : .discard
    }

    /// The nearest `.tools` folder at or above `root` that holds a tuwunel binary, or `root/.tools`.
    private static func toolsDirectory(near root: URL) -> URL {
        let manager = FileManager.default
        let candidates = sequence(first: root) { current in
            let parent = current.deletingLastPathComponent()
            return parent.path() == current.path() ? nil : parent
        }
        .map { $0.appending(path: ".tools", directoryHint: .isDirectory) }
        let found = candidates.first { manager.isExecutableFile(atPath: $0.appending(path: "bin/tuwunel").path()) }
        return found ?? root.appending(path: ".tools", directoryHint: .isDirectory)
    }
}
