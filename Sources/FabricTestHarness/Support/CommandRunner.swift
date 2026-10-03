internal import Foundation

/// Runs short system tools (`cp`, `hdiutil`, `pgrep`) and one-shot scripts to completion.
///
/// These calls last milliseconds to a second, so the caller's thread waits for them; long-lived processes go
/// through `ManagedProcess` instead.
enum CommandRunner {
    /// What a finished command produced.
    struct Output: Sendable, Equatable {
        /// The exit status.
        let status: Int32
        /// Standard output.
        let standardOutput: String
        /// Standard error.
        let standardError: String

        /// Standard output and standard error, for failure messages.
        var text: String {
            standardOutput + standardError
        }
    }

    /// Runs `executable` with `arguments`, feeds it `input` on standard input, and returns its status and
    /// output. The input is written completely before any output is read, so a tool must read all of its input
    /// before it writes much (the oracle scripts do).
    static func run(
        _ executable: String, _ arguments: [String], input: Data? = nil, environment: [String: String] = [:]
    ) throws(HarnessFailure) -> Output {
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        let output = Pipe()
        let errors = Pipe()
        let inputPipe = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = input == nil ? FileHandle.nullDevice : inputPipe
        do {
            try process.run()
        } catch {
            /* Process.run throws Cocoa errors; their text is the reason. */
            throw .launchFailed(name: executable, reason: "\(error)")
        }
        if let input {
            try? inputPipe.fileHandleForWriting.write(contentsOf: input)
            try? inputPipe.fileHandleForWriting.close()
        }
        let standardOutput = output.fileHandleForReading.readDataToEndOfFile()
        let standardError = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Output(
            status: process.terminationStatus, standardOutput: String(decoding: standardOutput, as: UTF8.self),
            standardError: String(decoding: standardError, as: UTF8.self))
    }
}
