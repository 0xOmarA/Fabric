import FabricSearch
import FabricTestScratch
import FabricTestScratchTesting
import Foundation

/// The Python counterpart of `.tools/venv`, run as a child process with a script and JSON on standard input.
enum PythonOracle {
    /// The repository root, derived from this file's location.
    static let repositoryRoot = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The interpreter (`FABRIC_PYTHON`, else `.tools/venv`).
    static func python() throws -> URL {
        let path = ProcessInfo.processInfo.environment["FABRIC_PYTHON"]
            ?? repositoryRoot.appending(path: ".tools/venv/bin/python").path(percentEncoded: false)
        guard FileManager.default.isExecutableFile(atPath: path) else {
            throw PythonOracleError.missing(path)
        }
        return URL(filePath: path)
    }

    /// Runs `script` with `input` on standard input and returns standard output; a non-zero exit is an error.
    static func run(_ script: String, input: Data) throws -> Data {
        let folder = try TestScratch.newFolder(named: "python")
        let scriptURL = folder.appending(path: "oracle.py")
        let inputURL = folder.appending(path: "input.json")
        let outputURL = folder.appending(path: "output.json")
        let errorURL = folder.appending(path: "error.txt")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try input.write(to: inputURL)
        FileManager.default.createFile(atPath: outputURL.path(percentEncoded: false), contents: nil)
        FileManager.default.createFile(atPath: errorURL.path(percentEncoded: false), contents: nil)
        let process = Process()
        process.executableURL = try python()
        process.arguments = [scriptURL.path(percentEncoded: false)]
        process.standardInput = try FileHandle(forReadingFrom: inputURL)
        let output = try FileHandle(forWritingTo: outputURL)
        let error = try FileHandle(forWritingTo: errorURL)
        process.standardOutput = output
        process.standardError = error
        try process.run()
        process.waitUntilExit()
        try output.close()
        try error.close()
        guard process.terminationStatus == 0 else {
            throw PythonOracleError.failed(try String(contentsOf: errorURL, encoding: .utf8))
        }
        return try Data(contentsOf: outputURL)
    }
}

/// Why the oracle could not answer.
enum PythonOracleError: Error {
    /// The interpreter is missing.
    case missing(String)
    /// The script exited with an error.
    case failed(String)
}
