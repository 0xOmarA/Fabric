package import Foundation
internal import FabricTestScratch

/// Where the harness finds its third-party counterparts and where it keeps what a run produces.
///
/// `scripts/test.sh` exports `FABRIC_REPO_ROOT`, `FABRIC_TUWUNEL`, `FABRIC_PYTHON` and `FABRIC_RUN_DIR`
/// (ES 1.13.6). Without them (a test started from Xcode or `swift test` directly) every
/// value is derived: the repository root from this file's location, and `.tools` from the nearest ancestor of
/// the repository that holds one, so a git worktree under the main checkout finds the main checkout's tools.
/// Those tools are only read, apart from the machine's cache (`cacheDirectory`, `.tools/cache` unless
/// `FABRIC_CACHE_DIR` names another folder): what is slow to make and the same for every run of the same inputs, the
/// server templates, the formatted disk images and the Python bytecode, is made once on this machine and reused by
/// every run (`MachineCache`). Without `FABRIC_RUN_DIR` the run folder lives in this process's test scratch
/// folder (`FabricTestScratch`), so what servers and peers write stays in this checkout's `.build` and goes when
/// the process exits (or at the next sweep after a crash), never in `.tools/run` where nothing removes it.
///
/// No variable puts a whole run behind a proxy profile: a test that depends on a server quirk takes a `ServerFace`
/// case and applies it to its own proxy listener (docs/TESTING.md rule 7).
package struct HarnessEnvironment: Sendable, Equatable {
    /// The repository root (the folder holding `Package.swift`).
    package let repositoryRoot: URL
    /// The `.tools` folder: binaries, the Python environment, run folders, the Matrix spec.
    package let toolsDirectory: URL
    /// The tuwunel executable.
    package let tuwunel: URL
    /// The Python interpreter of the test environment (nio, aiohttp, aiortc, jsonschema).
    package let python: URL
    /// The Python interpreter of Synapse's own environment (`scripts/install-synapse.sh`), which runs
    /// `synapse.app.homeserver` for `SynapseInstance`; `FABRIC_SYNAPSE_PYTHON` names another.
    package let synapsePython: URL
    /// The Matrix specification checkout (`data/api/client-server/*.yaml` inside).
    package let specDirectory: URL
    /// Where the folder of this run lives; instance folders live below it (`runDirectory()`).
    package let runFolder: RunFolder
    /// What runs on this machine reuse: the server templates (`TemplateStore`), the formatted disk images
    /// (`DiskImageTemplates`) and the Python bytecode (`PythonPeer`), each named by the inputs that made it.
    package let cacheDirectory: URL

    /// The environment of the running process.
    package static let current = HarnessEnvironment(variables: ProcessInfo.processInfo.environment)

    /// The folder of the Python counterparts, `Tests/Peers`.
    package var peersDirectory: URL {
        repositoryRoot.appending(path: "Tests/Peers", directoryHint: .isDirectory)
    }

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
        synapsePython = variables["FABRIC_SYNAPSE_PYTHON"].map { URL(filePath: $0) } ?? tools.appending(path: "synapse/venv/bin/python")
        specDirectory = tools.appending(path: "matrix-spec/data", directoryHint: .isDirectory)
        runFolder = variables["FABRIC_RUN_DIR"].map { .runner(URL(filePath: $0, directoryHint: .isDirectory)) } ?? .processScratch
        cacheDirectory =
            variables["FABRIC_CACHE_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? tools.appending(path: "cache", directoryHint: .isDirectory)
    }

    /// The folder of this run: the runner's `FABRIC_RUN_DIR`, or `harness` in this process's test scratch folder.
    ///
    /// The process folder is claimed on first use, which fails only when the repository's `.build` cannot be
    /// written; the harness then fails the test that needed a server instead of writing elsewhere.
    package func runDirectory() throws(HarnessFailure) -> URL {
        switch runFolder {
        case .runner(let folder):
            return folder
        case .processScratch:
            do {
                return try TestScratch.processFolder().appending(path: "harness", directoryHint: .isDirectory)
            } catch {
                throw .scratchUnavailable(error)
            }
        }
    }

    /// Where the run folder of a test process lives.
    package enum RunFolder: Sendable, Equatable {
        /// The folder `scripts/test.sh` made for its run (`FABRIC_RUN_DIR`); the runner keeps it for the logs of
        /// failed tests and prunes it after a day.
        case runner(URL)
        /// No runner: a folder inside this process's test scratch folder, deleted with it.
        case processScratch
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
