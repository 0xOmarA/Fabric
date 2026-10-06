import FabricTestScratch
import Foundation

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

    /// The environment children inherit from the test process.
    ///
    /// `FABRIC_SCRATCH_PATH` is dropped: when the suite runs under `scripts/test.sh --scratch-path`, the outer
    /// `swift test` holds that build folder's lock, so a child that ran SwiftPM there would wait forever.
    static var inheritedEnvironment: [String: String] {
        ProcessInfo.processInfo.environment.filter { $0.key != "FABRIC_SCRATCH_PATH" }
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
    /// good.
    static func run(
        _ executable: URL,
        arguments: [String] = [],
        environment: [String: String] = [:],
        currentDirectory: URL? = nil
    ) throws -> ProcessResult {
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
        let childTemporaryFolder = try makeScratchDirectory().path(percentEncoded: false)
        process.environment = inheritedEnvironment.merging(["TMPDIR": childTemporaryFolder]) { _, new in new }
            .merging(environment) { _, new in new }
        process.currentDirectoryURL = currentDirectory
        let output = try FileHandle(forWritingTo: outputURL)
        let error = try FileHandle(forWritingTo: errorURL)
        process.standardOutput = output
        process.standardError = error
        process.standardInput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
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
