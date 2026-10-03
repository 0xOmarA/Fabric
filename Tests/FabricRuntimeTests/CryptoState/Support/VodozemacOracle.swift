import Foundation

/// The vodozemac oracle (`Tests/Peers/EI/vodo_oracle.py`, EI 4.1 level L2) driven over JSON lines from a
/// plain child process, for the fixture generator: this test target does not link the harness.
///
/// ```swift
/// let oracle = try VodozemacOracle.start()
/// defer { oracle.stop() }
/// let group = try oracle.send("group_new", [:])
/// ```
final class VodozemacOracle {
    /// The Python process.
    private let process: Process
    /// Its standard input.
    private let input: FileHandle
    /// Its standard output.
    private let output: FileHandle
    /// Output bytes read but not yet consumed as a line.
    private var pending: [UInt8] = []
    /// The next request ID.
    private var nextID = 1

    /// Starts the oracle with the repository's venv Python.
    static func start() throws -> VodozemacOracle {
        let root = SchemaFixtureFiles.repositoryRoot
        return try VodozemacOracle(
            python: root.appending(path: ".tools/venv/bin/python"), script: root.appending(path: "Tests/Peers/EI/vodo_oracle.py"))
    }

    /// Launches `script` under `python`.
    private init(python: URL, script: URL) throws {
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        process = Process()
        process.executableURL = python
        process.arguments = [script.path(percentEncoded: false)]
        process.environment = ProcessInfo.processInfo.environment.merging(
            ["PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1"]) { _, new in new }
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice
        input = inputPipe.fileHandleForWriting
        output = outputPipe.fileHandleForReading
        try process.run()
    }

    /// Sends one command and returns its result object; a protocol failure or a refusal throws.
    func send(_ command: String, _ arguments: [String: Any]) throws -> [String: Any] {
        let id = nextID
        nextID += 1
        let request = try JSONSerialization.data(withJSONObject: ["id": id, "cmd": command, "args": arguments])
        try input.write(contentsOf: request + Data([0x0A]))
        let line = try readLine()
        guard let answer = try JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
            answer["ok"] as? Bool == true, let result = answer["result"] as? [String: Any]
        else {
            throw OracleError.failed(command, String(decoding: line, as: UTF8.self))
        }
        if let accepted = result["accepted"] as? Bool, !accepted {
            throw OracleError.refused(command, String(decoding: line, as: UTF8.self))
        }
        return result
    }

    /// Closes standard input and waits for the oracle to exit.
    func stop() {
        try? input.close()
        process.waitUntilExit()
    }

    /// The next output line, without its newline.
    private func readLine() throws -> [UInt8] {
        while true {
            if let newline = pending.firstIndex(of: 0x0A) {
                let line = Array(pending[..<newline])
                pending.removeFirst(newline + 1)
                return line
            }
            let chunk = output.availableData
            guard !chunk.isEmpty else {
                throw OracleError.exited
            }
            pending += chunk
        }
    }
}

/// Why the oracle could not answer.
enum OracleError: Error {
    /// The answer was not a successful result.
    case failed(String, String)
    /// vodozemac refused the input.
    case refused(String, String)
    /// The process closed its output.
    case exited
}
