import FabricAPI
import FabricJSON
import FabricTestScratch
import Foundation

/// Why a fixture or a counterpart could not be used.
enum FixtureError: Error {
    /// The Python counterpart of `.tools/venv` is missing.
    case pythonMissing(String)
    /// The specification checkout of `.tools/matrix-spec` is missing.
    case specMissing(String)
    /// The Ruby generator printed nothing usable.
    case generatorFailed(String)
    /// A fixture file did not have the expected shape.
    case malformed(String)
}

/// Reference data from the pinned Matrix specification and independent checks.
enum SpecFixtures {
    /// The repository root, derived from this file's location.
    static let repositoryRoot = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The folder `.tools`, which is git-ignored and so lives only in the main checkout when the tests run
    /// from a git worktree (`<main>/.claude/worktrees/<name>`).
    static func toolsDirectory() throws -> URL {
        let own = repositoryRoot.appending(path: ".tools", directoryHint: .isDirectory)
        let main = repositoryRoot.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: ".tools", directoryHint: .isDirectory)
        guard let found = [own, main].first(where: { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) })
        else {
            throw FixtureError.specMissing(own.path(percentEncoded: false))
        }
        return found
    }

    /// The Python interpreter of the third-party counterparts (`FABRIC_PYTHON`, else `.tools/venv`).
    static func python() throws -> URL {
        let path =
            try ProcessInfo.processInfo.environment["FABRIC_PYTHON"]
            ?? toolsDirectory().appending(path: "venv/bin/python").path(percentEncoded: false)
        guard FileManager.default.isExecutableFile(atPath: path) else {
            throw FixtureError.pythonMissing(path)
        }
        return URL(filePath: path)
    }

    /// The Matrix specification checkout (`FABRIC_SPEC_DIR`, else `.tools/matrix-spec`).
    static func specDirectory() throws -> URL {
        let path =
            try ProcessInfo.processInfo.environment["FABRIC_SPEC_DIR"]
            ?? toolsDirectory().appending(path: "matrix-spec").path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else {
            throw FixtureError.specMissing(path)
        }
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    /// Check the generated code and read the matching request and response examples once.
    private static let checkedExamples = Result {
        let script = repositoryRoot.appending(path: "scripts/gen-endpoints.rb").path(percentEncoded: false)
        let spec = try specDirectory().path(percentEncoded: false)
        let output = try run(URL(filePath: "/usr/bin/ruby"), arguments: [script, "--spec", spec, "--check", "--examples"])
        guard output.status == 0 else { throw FixtureError.generatorFailed(output.standardError) }
        return try JSONDocument.parse(output.standardOutput)
    }

    struct Example {
        /// The spec `operationId`.
        let operation: OperationID
        /// `request` or `response`.
        let kind: String
        /// The status of a response example.
        let status: Int?
        /// The example's name in the YAML.
        let name: String
        /// The example value.
        let value: JSONValue
    }

    static func examples() throws -> [Example] {
        try checkedExamples.get().root.elements().map { entry in
            let id = try entry.decode(String.self, at: "operationId")
            guard let operation = OperationID(rawValue: id) else { throw FixtureError.malformed(id) }
            return Example(
                operation: operation, kind: try entry.decode(String.self, at: "kind"),
                status: try entry.decodeOptional(Int.self, at: "status"), name: try entry.decode(String.self, at: "name"),
                value: try entry.member("value").value())
        }
    }

    /// The value with every object's members sorted by key and every number replaced by its double, so two
    /// values compare equal when they hold the same members and numbers whatever their order and spelling
    /// (`1`, `1.0`).
    static func normalised(_ value: JSONValue) -> JSONValue {
        switch value {
        case .object(let object):
            .object(
                JSONObject(
                    members: object.members.sorted { $0.key < $1.key }
                        .map { JSONObject.Member(key: $0.key, value: normalised($0.value)) }))
        case .array(let values):
            .array(values.map(normalised))
        case .number(let number):
            .string("number:\(number.double())")
        case .null, .bool, .string:
            value
        }
    }

    /// The root view of a value, encoded and parsed again.
    static func view(of value: JSONValue) throws -> JSONView {
        try JSONDocument.parse(value.encoded()).root
    }

    /// Runs an executable to completion; output goes through files so a chatty child never blocks.
    /// The files live in a scratch scope that is deleted when the child's output has been read.
    static func run(_ executable: URL, arguments: [String], input: Data? = nil) throws -> ProcessOutput {
        try withScratchDirectory(named: "api-run") { scratch in
            let outputURL = scratch.appending(path: "stdout")
            let errorURL = scratch.appending(path: "stderr")
            FileManager.default.createFile(atPath: outputURL.path(percentEncoded: false), contents: nil)
            FileManager.default.createFile(atPath: errorURL.path(percentEncoded: false), contents: nil)
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            let output = try FileHandle(forWritingTo: outputURL)
            let error = try FileHandle(forWritingTo: errorURL)
            process.standardOutput = output
            process.standardError = error
            let inputURL = scratch.appending(path: "stdin")
            FileManager.default.createFile(atPath: inputURL.path(percentEncoded: false), contents: input ?? Data())
            process.standardInput = try FileHandle(forReadingFrom: inputURL)
            try process.run()
            process.waitUntilExit()
            try output.close()
            try error.close()
            return ProcessOutput(
                status: process.terminationStatus, standardOutput: try Data(contentsOf: outputURL),
                standardError: try String(contentsOf: errorURL, encoding: .utf8))
        }
    }

    /// Runs `script` with the counterpart Python and the given arguments.
    /// Standard input carries `input` as UTF-8 bytes; arguments would be normalised by the operating system.
    static func runPython(_ script: String, arguments: [String], input: Data? = nil) throws -> ProcessOutput {
        let interpreter = try python()
        return try withScratchDirectory(named: "api-python") { scratch in
            let file = scratch.appending(path: "script.py")
            try script.write(to: file, atomically: true, encoding: .utf8)
            return try run(interpreter, arguments: [file.path(percentEncoded: false)] + arguments, input: input)
        }
    }
}

/// What a finished child process produced.
struct ProcessOutput {
    /// Exit status.
    let status: Int32
    /// Everything written to standard output.
    let standardOutput: Data
    /// Everything written to standard error, as text.
    let standardError: String
}
