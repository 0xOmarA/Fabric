import FabricTestScratch
import FabricTestScratchTesting
import Foundation

/// What a finished child process produced.
struct OracleOutput: Sendable {
    /// Exit status.
    let status: Int32
    /// Standard output.
    let standardOutput: Data
    /// Standard error as text.
    let standardError: String
}

/// The Python counterpart of `.tools/venv` (`jsonschema` among its packages), run on scripts in the test's scratch
/// folder with `-I`, so nothing beside the script is imported.
enum PythonOracle {
    /// Why the oracle could not run.
    enum Failure: Error {
        /// The interpreter is missing.
        case missing(String)
    }

    /// The repository root.
    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    /// Runs `script` with `arguments` to completion; output goes through files so a chatty child never blocks.
    static func run(_ script: String, arguments: [String]) throws -> OracleOutput {
        let interpreter = ProcessInfo.processInfo.environment["FABRIC_PYTHON"]
            ?? root.appending(path: ".tools/venv/bin/python").path(percentEncoded: false)
        guard FileManager.default.isExecutableFile(atPath: interpreter) else {
            throw Failure.missing(interpreter)
        }
        let scratch = try TestScratch.newFolder(named: "python")
        let scriptURL = scratch.appending(path: "oracle.py")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        let outputURL = scratch.appending(path: "stdout")
        let errorURL = scratch.appending(path: "stderr")
        FileManager.default.createFile(atPath: outputURL.path(percentEncoded: false), contents: nil)
        FileManager.default.createFile(atPath: errorURL.path(percentEncoded: false), contents: nil)
        let process = Process()
        process.executableURL = URL(filePath: interpreter)
        process.arguments = ["-I", scriptURL.path(percentEncoded: false)] + arguments
        let output = try FileHandle(forWritingTo: outputURL)
        let error = try FileHandle(forWritingTo: errorURL)
        process.standardOutput = output
        process.standardError = error
        process.standardInput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try output.close()
        try error.close()
        return OracleOutput(
            status: process.terminationStatus, standardOutput: try Data(contentsOf: outputURL),
            standardError: try String(contentsOf: errorURL, encoding: .utf8))
    }
}
