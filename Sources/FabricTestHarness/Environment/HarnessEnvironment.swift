package import Foundation
internal import FabricTestScratch

/// Where the harness finds its third-party counterparts and where it keeps what a run produces.
///
/// `scripts/test.sh` exports `FABRIC_REPO_ROOT`, `FABRIC_TUWUNEL`, `FABRIC_PYTHON`, `FABRIC_RUN_DIR` and
/// `FABRIC_MAX_SERVERS` (ES 1.13.6). Without them (a test started from Xcode or `swift test` directly) every
/// value is derived: the repository root from this file's location, and `.tools` from the nearest ancestor of
/// the repository that holds one, so a git worktree under the main checkout finds the main checkout's tools.
/// Those tools are only read, apart from the machine's cache (`cacheDirectory`, `.tools/cache` unless
/// `FABRIC_CACHE_DIR` names another folder): what is slow to make and the same for every run of the same inputs, the
/// server templates, the formatted disk images and the Python bytecode, is made once on this machine and reused by
/// every run (`MachineCache`). Without `FABRIC_RUN_DIR` the run folder lives in this process's test scratch
/// folder (`FabricTestScratch`), so what servers and peers write stays in this checkout's `.build` and goes when
/// the process exits (or at the next sweep after a crash), never in `.tools/run` where nothing removes it.
///
/// `FABRIC_PROXY_PROFILE` (`spec-minimum`, `lazy-everywhere`, `hostile` or `skewed-age`) runs the process's tests
/// under the fault-matrix sweep of PLAN W13.1: every server the harness starts sits behind a fault proxy that
/// applies that profile to Fabric's requests (`ProfileSweep`).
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
    /// Where the folder of this run lives; instance folders live below it (`runDirectory()`).
    package let runFolder: RunFolder
    /// What runs on this machine reuse: the server templates (`TemplateStore`), the formatted disk images
    /// (`DiskImageTemplates`) and the Python bytecode (`PythonPeer`), each named by the inputs that made it.
    package let cacheDirectory: URL
    /// How many exclusive tuwunel instances (`TuwunelInstance.start`) may run at once in this process; the shared
    /// servers of `ServerFarm`, one per configuration, take no slot.
    package let maximumServers: Int
    /// Whether the servers of this process run under a profile of the fault-matrix sweep.
    package let profileSweep: ProfileSweep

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
        runFolder = variables["FABRIC_RUN_DIR"].map { .runner(URL(filePath: $0, directoryHint: .isDirectory)) } ?? .processScratch
        cacheDirectory =
            variables["FABRIC_CACHE_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? tools.appending(path: "cache", directoryHint: .isDirectory)
        maximumServers = variables["FABRIC_MAX_SERVERS"].flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil } ?? Self.defaultMaximumServers
        profileSweep = ProfileSweep(variable: variables["FABRIC_PROXY_PROFILE"])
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

/// The fault-matrix sweep's profile for this process (PLAN W13.1; DC 6.10; ES 4.4 "spec-minimum run").
///
/// Under a sweep every `TuwunelInstance` starts a `FaultProxy` in front of its server and hands out the proxy's
/// address as `baseURL`; the proxy applies the profile only to requests whose `User-Agent` names Fabric
/// (`ProfileClients.userAgentPrefix`), so the counterparts and the harness's own requests see the server as it is.
package enum ProfileSweep: Sendable, Equatable {
    /// No sweep: servers are reached directly.
    case off
    /// Servers sit behind a proxy with this profile.
    case on(ProxyProfile)
    /// `FABRIC_PROXY_PROFILE` names no profile; every server start fails with the value, so a mistyped sweep never
    /// passes as a plain run.
    case refused(String)

    /// How Fabric's requests start their `User-Agent` (FabricNet's `URLSessionTransport`).
    package static let fabricUserAgentPrefix = "Fabric/"

    /// Whether this sweep runs a profile of `kind`: a test whose oracle reads what that profile changes on purpose
    /// (tuwunel's complete member events, its timeline as sent) is disabled for it with the reason, so the sweep's
    /// remaining failures are findings.
    package func runs(_ kind: ProfileKind) -> Bool {
        switch (self, kind) {
        case (.on(.specMinimum), .specMinimum), (.on(.lazyEverywhere), .lazyEverywhere), (.on(.hostile), .hostile),
            (.on(.skewedAge), .skewedAge):
            true
        case (.on, _), (.off, _), (.refused, _):
            false
        }
    }

    /// What the sweep does to the `unsigned.age` of the events Fabric receives, for oracles that classify events by
    /// their age (PN 1.3.4): `spec-minimum` leaves it out (bookkeeping a server may skip), `skewed-age` shifts it.
    package var age: SweptAge {
        switch self {
        case .on(.specMinimum): .omitted
        case .on(.skewedAge(let age, _, _)): .shifted(age)
        case .on(.lazyEverywhere), .on(.hostile), .off, .refused: .unchanged
        }
    }

    /// The sweep `variable` asks for: `off` when it is absent or empty.
    init(variable: String?) {
        switch variable {
        case .none, "":
            self = .off
        case "spec-minimum":
            self = .on(.specMinimum)
        case "lazy-everywhere":
            self = .on(.lazyEverywhere)
        case "hostile":
            self = .on(.hostile)
        case "skewed-age":
            // PN-S17's skew: a federated sender's clock 70 s behind in `age` and 300 s behind in timestamps.
            self = .on(.skewedAge(age: .seconds(70), timestamp: .seconds(-300), date: nil))
        case .some(let other):
            self = .refused(other)
        }
    }
}

/// What a sweep does to the `unsigned.age` Fabric reads (`ProfileSweep.age`).
package enum SweptAge: Sendable, Equatable {
    /// The server's age, as sent.
    case unchanged
    /// The server's age plus this shift.
    case shifted(Duration)
    /// No age at all.
    case omitted
}

/// The four profiles of the sweep by name, without their parameters.
package enum ProfileKind: Sendable, Equatable {
    /// `spec-minimum`.
    case specMinimum
    /// `lazy-everywhere`.
    case lazyEverywhere
    /// `hostile`.
    case hostile
    /// `skewed-age`.
    case skewedAge
}
