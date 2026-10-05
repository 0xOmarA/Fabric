package import Foundation
internal import Synchronization

/// A child process the harness started: its pid, its log, its output lines and its way to die.
///
/// Every process the harness starts is tied to the test process by a lifeline, so a test that crashes leaves
/// nothing behind (ES 1.13.1): servers run under a shell wrapper that stops them when its standard input
/// closes, and peers read their own standard input and exit on end of file. The write end of that pipe is held
/// only here, so the kernel closes it when the test process dies, whatever the cause.
package final class ManagedProcess: Sendable {
    /// A short name for failures and logs (`tuwunel`, `nio-peer`).
    package let name: String
    /// The operating-system process identifier. For a lifeline process this is the wrapper shell; the server
    /// is its child (`childProcessIdentifiers`).
    package let processIdentifier: Int32
    /// The file that receives standard error (and standard output for `ProcessOutput.log`).
    package let logFile: URL
    /// Lines of standard output when the spec asked for `ProcessOutput.lines`; empty otherwise.
    package let output: LineBuffer

    /// The exit, recorded by the termination handler.
    private let exitState: ExitState
    /// The write end of the standard-input pipe, until closed.
    private let input: Mutex<FileHandle?>

    /// Starts the process described by `spec`.
    package static func launch(_ spec: ProcessSpec) throws(HarnessFailure) -> ManagedProcess {
        Self.ignoreBrokenPipes
        let manager = FileManager.default
        guard manager.createFile(atPath: spec.logFile.path(), contents: nil) else {
            throw .fileSystem(operation: "create log", path: spec.logFile.path(), reason: "createFile failed")
        }
        let log: FileHandle
        do {
            log = try FileHandle(forWritingTo: spec.logFile)
        } catch {
            /* FileHandle only throws Cocoa errors; their text is the reason. */
            throw .fileSystem(operation: "open log", path: spec.logFile.path(), reason: String(describing: error))
        }
        let process = Process()
        switch spec.input {
        case .none, .commands:
            process.executableURL = spec.executable
            process.arguments = spec.arguments
        case .lifeline:
            process.executableURL = URL(filePath: "/bin/sh")
            process.arguments = ["-c", Self.lifelineScript, spec.executable.path()] + spec.arguments
        }
        process.environment = ProcessInfo.processInfo.environment.merging(spec.environment) { _, new in new }
        process.standardError = log
        let output = LineBuffer()
        let outputPipe = Pipe()
        switch spec.output {
        case .log:
            process.standardOutput = log
        case .lines:
            process.standardOutput = outputPipe
            Self.feed(output, from: outputPipe.fileHandleForReading)
        }
        let inputPipe = Pipe()
        switch spec.input {
        case .none:
            process.standardInput = FileHandle.nullDevice
        case .lifeline, .commands:
            process.standardInput = inputPipe
        }
        let exitState = ExitState()
        process.terminationHandler = { finished in
            exitState.record(reason: finished.terminationReason, status: finished.terminationStatus)
        }
        do {
            try process.run()
        } catch {
            /* Process.run throws Cocoa errors; their text is the reason. */
            throw .launchFailed(name: spec.name, reason: String(describing: error))
        }
        try? log.close()
        if case .lines = spec.output {
            try? outputPipe.fileHandleForWriting.close()
        }
        let writeEnd: FileHandle?
        switch spec.input {
        case .none:
            writeEnd = nil
        case .lifeline, .commands:
            try? inputPipe.fileHandleForReading.close()
            writeEnd = inputPipe.fileHandleForWriting
        }
        return ManagedProcess(
            name: spec.name, processIdentifier: process.processIdentifier, logFile: spec.logFile, output: output,
            exitState: exitState, input: writeEnd)
    }

    /// Writing to a counterpart that died must fail with an error the test can read, not end the test process
    /// with `SIGPIPE`. The first launch switches the signal off for the whole process.
    private static let ignoreBrokenPipes: Void = { _ = signal(SIGPIPE, SIG_IGN) }()

    /// Appends everything written to `reader` to `output` until end of file, then closes `output`.
    ///
    /// The handler holds `reader` itself and lets go of it only at end of file. Nothing else keeps the read end
    /// alive: Foundation releases the `Process`, and with it the pipe, once the child exits, and a released
    /// handle closes its descriptor. Without that hold, an exit handled before the handler ran (routine on a
    /// loaded machine) would drop the bytes still in the pipe, and the stream would never end.
    private static func feed(_ output: LineBuffer, from reader: FileHandle) {
        reader.readabilityHandler = { _ in
            let data = reader.availableData
            guard data.isEmpty else {
                output.append(data)
                return
            }
            output.close()
            reader.readabilityHandler = nil
        }
    }

    /// The wrapper of ES 1.13.1: `$0` is the server, the rest its arguments. A background reader of the
    /// lifeline stops the server (after resuming it, in case a test stopped it) once standard input reaches
    /// end of file, which also happens when the test process dies. The wrapper itself waits for the server, so
    /// a server that exits on its own (a refused configuration) ends the wrapper at once and the harness sees
    /// the exit instead of waiting out a timeout. The server is started before the reader, so the reader
    /// only needs the lifeline duplicated onto descriptor 3 (background commands read the null device).
    private static let lifelineScript =
        "exec 3<&0; \"$0\" \"$@\" </dev/null 3<&- & pid=$!; { cat <&3 >/dev/null; kill -CONT $pid 2>/dev/null; kill -INT $pid 2>/dev/null; } & wait $pid"

    /// Wraps a launched process.
    private init(
        name: String, processIdentifier: Int32, logFile: URL, output: LineBuffer, exitState: ExitState,
        input: FileHandle?
    ) {
        self.name = name
        self.processIdentifier = processIdentifier
        self.logFile = logFile
        self.output = output
        self.exitState = exitState
        self.input = Mutex(input)
    }

    /// How the process ended; `nil` while it runs.
    package var exit: ProcessExit? {
        exitState.value
    }

    /// Delivers `signal` to the process, unless it already ended (its pid could belong to someone else).
    package func send(_ signal: ProcessSignal) {
        guard exit == nil else {
            return
        }
        kill(processIdentifier, signal.number)
    }

    /// Writes one command line to the process's standard input.
    package func send(line: String) throws(HarnessFailure) {
        if let exit {
            throw HarnessFailure.processExited(name: name, exit: exit, logTail: logTail(lines: 50))
        }
        try input.withLock { handle throws(HarnessFailure) in
            guard let handle else {
                throw .transport(reason: "\(name) has no open standard input")
            }
            do {
                try handle.write(contentsOf: Data((line + "\n").utf8))
            } catch {
                /* FileHandle.write throws Cocoa errors; their text is the reason. */
                throw .transport(reason: "writing to \(name): \(error)")
            }
        }
    }

    /// Closes standard input: the lifeline signal for servers and peers alike.
    package func closeInput() {
        input.withLock { handle in
            try? handle?.close()
            handle = nil
        }
    }

    /// Waits for the process to end; `nil` when it is still running after `timeout`.
    package func waitForExit(timeout: Duration) async -> ProcessExit? {
        try? await eventuallyFinds("\(name) exits", timeout: timeout) { () async throws -> ProcessExit? in exit }
    }

    /// The last `lines` lines of the log, for failure messages.
    package func logTail(lines: Int) -> String {
        guard let text = try? String(contentsOf: logFile, encoding: .utf8) else {
            return ""
        }
        return text.split(separator: "\n", omittingEmptySubsequences: false).suffix(lines).joined(separator: "\n")
    }

    /// The identifiers of the processes started by this one (the server below its lifeline wrapper).
    package func childProcessIdentifiers() -> [Int32] {
        ProcessTree.children(of: processIdentifier)
    }
}

/// Everything needed to start one child process.
package struct ProcessSpec: Sendable {
    /// A short name for failures and logs.
    package var name: String
    /// The program to run.
    package var executable: URL
    /// Its arguments.
    package var arguments: [String]
    /// Variables added to the test process's environment.
    package var environment: [String: String]
    /// The file receiving standard error and, for `ProcessOutput.log`, standard output.
    package var logFile: URL
    /// What the process reads.
    package var input: ProcessInput
    /// Where its standard output goes.
    package var output: ProcessOutput

    /// A spec; `input` and `output` default to the quietest choices.
    package init(
        name: String, executable: URL, arguments: [String] = [], environment: [String: String] = [:], logFile: URL,
        input: ProcessInput = .none, output: ProcessOutput = .log
    ) {
        self.name = name
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.logFile = logFile
        self.input = input
        self.output = output
    }
}

/// What a child process reads from standard input.
package enum ProcessInput: Sendable, Equatable {
    /// Nothing (the null device).
    case none
    /// A pipe that only serves as lifeline: the process runs under the stdin wrapper of ES 1.13.1.
    case lifeline
    /// A pipe the harness writes command lines to; the process exits itself on end of file.
    case commands
}

/// Where a child process's standard output goes.
package enum ProcessOutput: Sendable, Equatable {
    /// Into the log file next to standard error.
    case log
    /// Into the process's `LineBuffer`, up to end of file: lines written just before the process exited, or by
    /// its children after it exited, arrive too.
    case lines
}

/// The signals tests send to processes.
package enum ProcessSignal: Sendable, Equatable {
    /// `SIGKILL`: the process dies with no chance to clean up.
    case kill
    /// `SIGSTOP`: the process freezes, holding its locks.
    case stop
    /// `SIGCONT`: a stopped process continues.
    case resume
    /// `SIGINT`: the polite shutdown request.
    case interrupt
    /// `SIGTERM`.
    case terminate

    /// The signal number.
    package var number: Int32 {
        switch self {
        case .kill: SIGKILL
        case .stop: SIGSTOP
        case .resume: SIGCONT
        case .interrupt: SIGINT
        case .terminate: SIGTERM
        }
    }
}

/// The exit of a process, written by the termination handler and read by tests.
private final class ExitState: Sendable {
    /// The recorded exit.
    private let storage = Mutex<ProcessExit?>(nil)

    /// The exit once recorded.
    var value: ProcessExit? {
        storage.withLock { $0 }
    }

    /// Records how the process ended.
    func record(reason: Process.TerminationReason, status: Int32) {
        storage.withLock { storage in
            switch reason {
            case .exit: storage = .exited(status)
            case .uncaughtSignal: storage = .signaled(status)
            @unknown default: storage = .exited(status)
            }
        }
    }
}

/// Child lookup through `pgrep`, for processes that run below a lifeline wrapper.
private enum ProcessTree {
    /// The direct children of `parent`.
    static func children(of parent: Int32) -> [Int32] {
        guard let output = try? CommandRunner.run("/usr/bin/pgrep", ["-P", String(parent)]) else {
            return []
        }
        return output.text.split(separator: "\n").compactMap { Int32($0) }
    }
}
