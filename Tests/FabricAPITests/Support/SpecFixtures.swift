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

/// The checked-in fixtures under `Tests/Fixtures/spec` and the counterparts that check them.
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

    /// The bytes of a file under `Tests/Fixtures/spec`.
    static func fixture(_ name: String) throws -> [UInt8] {
        [UInt8](try Data(contentsOf: repositoryRoot.appending(path: "Tests/Fixtures/spec/\(name)")))
    }

    /// The parsed document of a fixture.
    static func document(_ name: String) throws -> JSONDocument {
        try JSONDocument.parse(try fixture(name))
    }

    /// One operation of `manifest.json`.
    struct ManifestOperation: Equatable {
        /// The spec `operationId`.
        let operationId: String
        /// The OpenAPI file stem, or `nil` for the OAuth endpoints.
        let file: String?
        /// `GET`, `PUT`, `POST` or `DELETE`.
        let method: String
        /// The prefix family name.
        let base: String
        /// The path template relative to the prefix family.
        let path: String
        /// The effect class name.
        let effect: String
        /// The rate class name.
        let rateClass: String
        /// The authentication requirement name.
        let auth: String
        /// Whether the operation is in the specification.
        let specOperation: Bool
    }

    /// The operations of `manifest.json`.
    static func manifest() throws -> [ManifestOperation] {
        try document("manifest.json").root.member("operations").elements().map { entry in
            ManifestOperation(
                operationId: try entry.decode(String.self, at: "operationId"),
                file: try entry.decodeOptional(String.self, at: "file"),
                method: try entry.decode(String.self, at: "method"), base: try entry.decode(String.self, at: "base"),
                path: try entry.decode(String.self, at: "path"), effect: try entry.decode(String.self, at: "effect"),
                rateClass: try entry.decode(String.self, at: "rateClass"), auth: try entry.decode(String.self, at: "auth"),
                specOperation: try entry.decode(Bool.self, at: "specOperation"))
        }
    }

    /// One example of `examples.json`.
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

    /// The examples of `examples.json`.
    static func examples() throws -> [Example] {
        try document("examples.json").root.elements().map { entry in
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
