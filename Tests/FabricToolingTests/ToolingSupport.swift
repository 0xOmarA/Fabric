import FabricTestScratch
import Foundation
import Synchronization

/// What a finished child process produced.
struct ProcessResult: Sendable {
    /// Exit status of the process.
    let status: Int32
    /// Everything the process wrote to standard output.
    let standardOutput: String
    /// Everything the process wrote to standard error.
    let standardError: String
}

/// Failures of the helpers in this file.
enum ToolingError: Error {
    /// A scratch file or folder could not be prepared.
    case scratchSetupFailed(String)
    /// The runner under test exited with a failure or made other `swift` calls than the helper expects.
    case runnerCallsUnexpected(String)
}

/// Locations and process helpers shared by the tooling tests.
enum Tooling {
    /// The repository root, derived from the location of this file.
    static let repositoryRoot: URL = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    /// The folder holding one sub-folder per lint rule, each with `bad*` and `good*` fixture roots.
    static let lintFixtures: URL = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .appending(path: "Fixtures/lint", directoryHint: .isDirectory)

    /// The git settings of every child: no user or system configuration (no signing, hooks, templates, excludes
    /// or aliases of the machine), a fixed identity and no prompt. `GIT_CONFIG_GLOBAL` alone still leaves the
    /// user's `$XDG_CONFIG_HOME/git/ignore` and `attributes`, which git reads by default, so the two settings that
    /// name them point at `/dev/null`.
    static let gitIsolation = [
        "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_TERMINAL_PROMPT": "0",
        "GIT_CONFIG_COUNT": "2", "GIT_CONFIG_KEY_0": "core.excludesFile", "GIT_CONFIG_VALUE_0": "/dev/null",
        "GIT_CONFIG_KEY_1": "core.attributesFile", "GIT_CONFIG_VALUE_1": "/dev/null",
        "GIT_AUTHOR_NAME": "Fabric Tests", "GIT_AUTHOR_EMAIL": "tests@fabric.invalid",
        "GIT_COMMITTER_NAME": "Fabric Tests", "GIT_COMMITTER_EMAIL": "tests@fabric.invalid",
    ]

    /// What the machine queue (.tools/testq/q) sets for a test job so that `scripts/test.sh` bounds the whole run:
    /// test processes at once and tests at once in each.
    static let queueShare: Set<String> = ["FABRIC_TEST_PROCESSES", "FABRIC_TEST_WIDTH"]

    /// The environment a child inherits from `base`, the test process's environment.
    ///
    /// `FABRIC_SCRATCH_PATH` is dropped: when the suite runs under `scripts/test.sh --scratch-path`, the outer
    /// `swift test` holds that build folder's lock, so a child that ran SwiftPM there would wait forever. Every
    /// `GIT_*` variable is dropped and ``gitIsolation`` set, so neither a scratch repository's git calls nor the git
    /// that `lint.sh` or `test.sh` runs read the machine's git configuration. The machine queue's share for the job
    /// (``queueShare``) is dropped too: a runner a test starts must take its widths from the test, never from the job
    /// the test runs in.
    static func childEnvironment(inheriting base: [String: String]) -> [String: String] {
        base.filter { $0.key != "FABRIC_SCRATCH_PATH" && !$0.key.hasPrefix("GIT_") && !queueShare.contains($0.key) }
            .merging(gitIsolation) { _, new in new }
    }

    /// A repository script by file name.
    static func script(_ name: String) -> URL {
        repositoryRoot.appending(path: "scripts/\(name)")
    }

    /// Runs an executable to completion with the given extra environment and returns its output.
    ///
    /// Output goes through files so a chatty child can never fill a pipe and block. The child's `TMPDIR` is a new
    /// folder of the test's scratch scope unless `environment` names one: SwiftPM, which a child may start, puts
    /// lock files and `TemporaryDirectory.*` folders there, and the test process's own `TMPDIR` would keep them for
    /// good. Each run of `scripts/lint.sh` and `scripts/bench.sh` a child makes keeps its run folders in that folder
    /// too (`FABRIC_LINT_TMP_ROOT`, `FABRIC_BENCH_TMP_ROOT`), unless `environment` names them, so no two tests queue on
    /// one `.runs.lock` or sweep each other's run folders. The rest of the child's environment is
    /// ``childEnvironment(inheriting:)`` of `base`, then `environment`.
    ///
    /// The test's task suspends until the child exits (its termination handler resumes it) instead of blocking a
    /// thread of the cooperative pool, so tests that wait on children never starve the tests beside them; and no more
    /// than ``ChildLimiter/shared``'s capacity of children run at once, so a burst of tooling tests never runs more
    /// children than the Mac has cores.
    static func run(
        _ executable: URL,
        arguments: [String] = [],
        environment: [String: String] = [:],
        currentDirectory: URL? = nil,
        inheriting base: [String: String] = ProcessInfo.processInfo.environment
    ) async throws -> ProcessResult {
        let scratch = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let outputURL = scratch.appending(path: "stdout")
        let errorURL = scratch.appending(path: "stderr")
        guard
            FileManager.default.createFile(atPath: outputURL.path(), contents: nil),
            FileManager.default.createFile(atPath: errorURL.path(), contents: nil)
        else {
            throw ToolingError.scratchSetupFailed(scratch.path())
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let childTemporaryFolder = try makeScratchDirectory()
        let runFolders = [
            "TMPDIR": childTemporaryFolder.path(percentEncoded: false),
            "FABRIC_LINT_TMP_ROOT": childTemporaryFolder.appending(path: "lint-tmp").path(percentEncoded: false),
            "FABRIC_BENCH_TMP_ROOT": childTemporaryFolder.appending(path: "bench-tmp").path(percentEncoded: false),
        ]
        process.environment = childEnvironment(inheriting: base).merging(runFolders) { _, new in new }
            .merging(environment) { _, new in new }
        process.currentDirectoryURL = currentDirectory
        let output = try FileHandle(forWritingTo: outputURL)
        let error = try FileHandle(forWritingTo: errorURL)
        process.standardOutput = output
        process.standardError = error
        process.standardInput = FileHandle.nullDevice
        let exit = ChildExit()
        process.terminationHandler = { _ in exit.signal() }
        await ChildLimiter.shared.acquire()
        do {
            try process.run()
        } catch {
            await ChildLimiter.shared.release()
            throw error
        }
        await exit.wait()
        await ChildLimiter.shared.release()
        try output.close()
        try error.close()
        return ProcessResult(
            status: process.terminationStatus,
            standardOutput: try String(contentsOf: outputURL, encoding: .utf8),
            standardError: try String(contentsOf: errorURL, encoding: .utf8))
    }

    /// Creates an empty folder in the test's scratch scope (FabricTestScratch, inside the repository), deleted
    /// with the scope: every suite of this target carries the `.scratchDirectory` trait.
    static func makeScratchDirectory() throws -> URL {
        try TestScratch.newFolder(named: "tooling")
    }

    /// Copies a fixture root into a fresh scratch folder so a tool's build products never land in the
    /// repository.
    static func copyToScratch(_ source: URL) throws -> URL {
        let target = try makeScratchDirectory().appending(path: "root", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: source, to: target)
        return target
    }
}

/// The exit of one child process, which its termination handler signals and the task that started it awaits.
///
/// The handler may run before the task starts waiting (a child that exits at once), so the signal is kept until the
/// wait comes, and a wait that comes first is resumed by the signal.
final class ChildExit: Sendable {
    /// Where the exit stands.
    private enum State {
        /// The child runs and nobody waits yet.
        case running
        /// A task waits for the exit.
        case awaited(CheckedContinuation<Void, Never>)
        /// The child exited.
        case exited
    }

    /// The state, shared by the handler's thread and the waiting task.
    private let state = Mutex(State.running)

    /// Records the exit and resumes the waiting task, if any; called once, by the termination handler.
    func signal() {
        let waiting = state.withLock { current -> CheckedContinuation<Void, Never>? in
            defer { current = .exited }
            if case .awaited(let continuation) = current {
                return continuation
            }
            return nil
        }
        waiting?.resume()
    }

    /// Returns once the child exited.
    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let exited = state.withLock { current -> Bool in
                if case .exited = current {
                    return true
                }
                current = .awaited(continuation)
                return false
            }
            if exited {
                continuation.resume()
            }
        }
    }
}

/// Caps the children the tooling tests run at once (``Tooling/run(_:arguments:environment:currentDirectory:inheriting:)``).
///
/// The tests of this target start their children all at once; without a cap a burst of runner and lint runs puts a few
/// hundred bash, perl and jq processes on the Mac's cores together, and every test's child crawls. A test that wants a
/// slot while all are taken waits, suspended, in the order it asked; the outcome of no test depends on the cap, only
/// how many children share the cores. Holders of a lock for a whole test (``FlockHolder``) take no slot, so a slot is
/// only ever held by a child that is about to end.
actor ChildLimiter {
    /// The one limiter of the test process: one slot per active core.
    static let shared = ChildLimiter(capacity: max(1, ProcessInfo.processInfo.activeProcessorCount))

    /// The number of children allowed at once.
    private let capacity: Int
    /// The slots taken now.
    private var taken = 0
    /// The tasks waiting for a slot, first come first served.
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// A limiter with `capacity` slots.
    init(capacity: Int) {
        self.capacity = capacity
    }

    /// Takes a slot, waiting for one when all are taken; every caller calls ``release()`` once its child ended or
    /// failed to start.
    func acquire() async {
        guard taken >= capacity else {
            taken += 1
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    /// Hands the slot to the first waiting task, or frees it.
    func release() {
        guard waiting.isEmpty else {
            waiting.removeFirst().resume()
            return
        }
        taken -= 1
    }
}

/// A value the test process computes once, in the scratch scope of the first test that asks, and every later caller
/// awaits: what the repository holds (its manifest, its tracked files) does not change while a test process runs, so
/// one child run serves every test that reads it.
actor ProcessOnce<Value: Sendable> {
    /// Computes the value; run once, by the first caller.
    private let compute: @Sendable () async throws -> Value
    /// The computation, once a caller started it.
    private var computation: Task<Value, any Error>?

    /// A value `compute` computes when first asked for.
    init(_ compute: @escaping @Sendable () async throws -> Value) {
        self.compute = compute
    }

    /// The value, computed now if no caller asked before; the computation inherits the first caller's scratch scope,
    /// which outlives it because that caller awaits it.
    func value() async throws -> Value {
        if let computation {
            return try await computation.value
        }
        let compute = compute
        let started = Task { try await compute() }
        computation = started
        return try await started.value
    }
}

/// The files of this repository's work tree.
enum RepositoryFiles {
    /// Every file of the work tree that git does not ignore, committed or not (`git ls-files --cached --others
    /// --exclude-standard`, less files deleted from the work tree), so the result depends on the files alone.
    static func tracked() async throws -> [String] {
        try await trackedOnce.value()
    }

    /// The one listing of tracked files per process.
    private static let trackedOnce = ProcessOnce<[String]> {
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/git"),
            arguments: ["-C", Tooling.repositoryRoot.path(percentEncoded: false), "ls-files", "--cached", "--others", "--exclude-standard"])
        let root = Tooling.repositoryRoot
        return Set(result.standardOutput.split(separator: "\n").map(String.init))
            .filter { FileManager.default.fileExists(atPath: root.appending(path: $0).path(percentEncoded: false)) }.sorted()
    }
}

/// The suites of scripts/test.sh's `run_suite` and the test targets each names with `--filter`.
enum RunnerSuites {
    /// Target -> suite for every `<suite>) swift_test <label> ... --filter <Target>Tests` line of `run_suite`.
    static func targetsNamedInRunSuite() throws -> [String: String] {
        let text = try String(contentsOf: Tooling.script("test.sh"), encoding: .utf8)
        let line = #/^\s*([a-z]+)\)\s*swift_test\s+\S+\s+(.*)$/#.anchorsMatchLineEndings()
        var named: [String: String] = [:]
        for match in text.matches(of: line) {
            for target in match.output.2.matches(of: #/--filter\s+(Fabric[A-Za-z]+Tests)\b/#) {
                named[String(target.output.1)] = String(match.output.1)
            }
        }
        return named
    }
}
