import FabricJSON
import Foundation
import Testing

/// The parent of every FabricProtocol suite. Serialized, so the Python counterparts of one suite never
/// overlap another's.
@Suite(.serialized) struct FabricProtocolSuite {}

/// What a finished child process produced.
struct ProcessOutput: Sendable {
    /// Exit status.
    let status: Int32
    /// Everything written to standard output.
    let standardOutput: Data
    /// Everything written to standard error, as text.
    let standardError: String
}

/// Failures of the test helpers.
enum SupportError: Error {
    /// The Python counterpart of `.tools/venv` is missing.
    case pythonMissing(String)
    /// The specification checkout of `.tools/matrix-spec` is missing.
    case specMissing(String)
    /// A scratch file could not be created.
    case scratchUnavailable(String)
    /// The Python helper printed something other than the expected JSON.
    case unreadableOutput(String)
}

/// Files, processes and the third-party counterparts shared by the FabricProtocol tests.
enum Support {
    /// The repository root, derived from this file's location.
    static let repositoryRoot = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The folder `.tools` of the repository, which is git-ignored and so lives only in the main checkout
    /// when the tests run from a git worktree (`<main>/.claude/worktrees/<name>`).
    static func toolsDirectory() throws -> URL {
        let own = repositoryRoot.appending(path: ".tools", directoryHint: .isDirectory)
        let main = repositoryRoot.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: ".tools", directoryHint: .isDirectory)
        guard let found = [own, main].first(where: { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) })
        else {
            throw SupportError.specMissing(own.path(percentEncoded: false))
        }
        return found
    }

    /// The Python interpreter of the third-party counterparts (`FABRIC_PYTHON`, else `.tools/venv`).
    static func python() throws -> URL {
        let path =
            try ProcessInfo.processInfo.environment["FABRIC_PYTHON"]
            ?? toolsDirectory().appending(path: "venv/bin/python").path(percentEncoded: false)
        guard FileManager.default.isExecutableFile(atPath: path) else {
            throw SupportError.pythonMissing(path)
        }
        return URL(filePath: path)
    }

    /// The Matrix specification checkout (`FABRIC_SPEC_DIR`, else `.tools/matrix-spec`).
    static func specDirectory() throws -> URL {
        let path =
            try ProcessInfo.processInfo.environment["FABRIC_SPEC_DIR"]
            ?? toolsDirectory().appending(path: "matrix-spec").path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else {
            throw SupportError.specMissing(path)
        }
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    /// A new empty scratch folder.
    static func scratchDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "fabric-protocol-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Runs `script` with the counterpart Python and the given arguments.
    static func runPython(_ script: String, arguments: [String]) throws -> ProcessOutput {
        let scratch = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let scriptURL = scratch.appending(path: "oracle.py")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        return try run(try python(), arguments: [scriptURL.path(percentEncoded: false)] + arguments)
    }

    /// Runs an executable to completion; output goes through files so a chatty child never blocks.
    static func run(_ executable: URL, arguments: [String]) throws -> ProcessOutput {
        let scratch = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let outputURL = scratch.appending(path: "stdout")
        let errorURL = scratch.appending(path: "stderr")
        guard FileManager.default.createFile(atPath: outputURL.path(percentEncoded: false), contents: nil),
            FileManager.default.createFile(atPath: errorURL.path(percentEncoded: false), contents: nil)
        else {
            throw SupportError.scratchUnavailable(scratch.path(percentEncoded: false))
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let output = try FileHandle(forWritingTo: outputURL)
        let error = try FileHandle(forWritingTo: errorURL)
        process.standardOutput = output
        process.standardError = error
        process.standardInput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try output.close()
        try error.close()
        return ProcessOutput(
            status: process.terminationStatus, standardOutput: try Data(contentsOf: outputURL),
            standardError: try String(contentsOf: errorURL, encoding: .utf8))
    }

    /// Parses a text that is known to be valid JSON.
    static func parse(_ text: String) throws -> JSONView {
        try JSONDocument.parse(Array(text.utf8)).root
    }

    /// The value with every object's members sorted by key, so two values compare equal when they hold the
    /// same members whatever their order.
    static func normalised(_ value: JSONValue) -> JSONValue {
        switch value {
        case .object(let object):
            .object(
                JSONObject(
                    members: object.members.sorted { $0.key < $1.key }
                        .map { JSONObject.Member(key: $0.key, value: normalised($0.value)) }))
        case .array(let values):
            .array(values.map(normalised))
        case .null, .bool, .number, .string:
            value
        }
    }
}
