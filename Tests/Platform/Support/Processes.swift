import Foundation

/// What a finished child process produced.
struct ProcessOutcome: Sendable {
    /// Exit status of the process.
    let status: Int32
    /// Everything the process wrote to standard output.
    let standardOutput: String
    /// Everything the process wrote to standard error.
    let standardError: String
}

/// Runs tools and repository scripts for the platform checks.
enum Processes {
    /// The environment children inherit. `FABRIC_SCRATCH_PATH` is dropped: the outer `swift test` holds that
    /// build folder's lock, so a child that ran SwiftPM there would wait forever.
    static var inheritedEnvironment: [String: String] {
        ProcessInfo.processInfo.environment.filter { $0.key != "FABRIC_SCRATCH_PATH" }
    }

    /// Runs `executable` to completion and returns its output; output goes through files so a chatty child can
    /// never fill a pipe and block.
    static func run(_ executable: URL, arguments: [String] = []) throws(PlatformCheckError) -> ProcessOutcome {
        let scratch = FileManager.default.temporaryDirectory
            .appending(path: "fabric-platform-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let outputURL = scratch.appending(path: "stdout")
        let errorURL = scratch.appending(path: "stderr")
        do {
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            try Data().write(to: outputURL)
            try Data().write(to: errorURL)
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            process.environment = inheritedEnvironment
            let output = try FileHandle(forWritingTo: outputURL)
            let error = try FileHandle(forWritingTo: errorURL)
            process.standardOutput = output
            process.standardError = error
            process.standardInput = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            try output.close()
            try error.close()
            return ProcessOutcome(
                status: process.terminationStatus,
                standardOutput: try String(contentsOf: outputURL, encoding: .utf8),
                standardError: try String(contentsOf: errorURL, encoding: .utf8))
        } catch {
            throw .processFailed("\(executable.path()): \(error)")
        }
    }

    /// Runs a script of the repository's `scripts/` folder.
    static func script(_ name: String, _ arguments: [String]) throws(PlatformCheckError) -> ProcessOutcome {
        try run(Repository.root.appending(path: "scripts/\(name)"), arguments: arguments)
    }

    /// Runs a tool by absolute path and fails unless it exits with status 0.
    @discardableResult
    static func tool(_ path: String, _ arguments: [String]) throws(PlatformCheckError) -> ProcessOutcome {
        let outcome = try run(URL(filePath: path), arguments: arguments)
        guard outcome.status == 0 else {
            throw .processFailed("\(path) \(arguments.joined(separator: " ")) exited \(outcome.status): \(outcome.standardError)")
        }
        return outcome
    }

    /// Whether a process with this pid exists (`kill(pid, 0)`).
    static func isAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0
    }

    /// Whether `pid` ends within `timeout`, polling every 200 ms.
    static func awaitExit(of pid: Int32, within timeout: Duration) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline, isAlive(pid) {
            try? await Task.sleep(for: .milliseconds(200))
        }
        return !isAlive(pid)
    }
}

/// Why a platform check could not do what it set out to do (as opposed to observing a wrong answer).
enum PlatformCheckError: Error, CustomStringConvertible {
    /// A child process could not be started or failed.
    case processFailed(String)
    /// An expected record did not appear in time.
    case timedOut(String)
    /// A file of the check could not be read or written.
    case fileFailed(String)

    /// The reason, as the test failure shows it.
    var description: String {
        switch self {
        case .processFailed(let reason): "process failed: \(reason)"
        case .timedOut(let reason): "timed out waiting for \(reason)"
        case .fileFailed(let reason): "file failed: \(reason)"
        }
    }
}
