package import Foundation
internal import Synchronization

/// A child process the harness started: its pid, its log, its output lines and its way to die.
///
/// Every process the harness starts is tied to the test process by a lifeline, so a test that crashes, is
/// cancelled or is killed leaves nothing behind (ES 1.13.1). A process that reads commands
/// (`ProcessInput.commands`, the peers) exits itself at the end of its standard input; every other process runs
/// under a shell wrapper whose standard input is the lifeline and which then replaces itself with the program,
/// so the pid, the signals tests send and the exit are the program's own. The wrapper first starts a background
/// reader of the lifeline that, at end of file, resumes the program, sends it `SIGTERM` and, when it is still
/// running after `shutdownGrace`, `SIGKILL`.
///
/// The write end of the lifeline is held only here: it is close-on-exec, so no child the test process starts in
/// any other way inherits it and keeps it open, and the kernel closes it when the test process dies, whatever the
/// cause. It is also closed as soon as the process exits, which ends the wrapper's reader at once.
package final class ManagedProcess: Sendable {
    /// How long the lifeline wrapper gives a process to shut down after `SIGTERM` before it sends `SIGKILL`.
    package static let shutdownGrace = Duration.seconds(5)

    /// A short name for failures and logs (`tuwunel`, `nio-peer`).
    package let name: String
    /// The operating-system process identifier of the program (the lifeline wrapper replaces itself with it).
    package let processIdentifier: Int32
    /// The file that receives standard error (and standard output for `ProcessOutput.log`).
    package let logFile: URL
    /// Lines of standard output when the spec asked for `ProcessOutput.lines`; empty otherwise.
    package let output: LineBuffer

    /// The exit, recorded by the termination handler.
    private let exitState: ExitState
    /// The write end of the standard-input pipe: the command channel of a peer, the lifeline of a wrapped process.
    private let input: StandardInput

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
        case .lifeline:
            process.executableURL = URL(filePath: "/bin/sh")
            process.arguments = ["-c", Self.lifelineScript, spec.executable.path()] + spec.arguments
        case .commands:
            process.executableURL = spec.executable
            process.arguments = spec.arguments
        }
        process.environment = ProcessInfo.processInfo.environment.merging(spec.environment) { _, new in new }
        process.standardError = log
        let output = LineBuffer()
        let outputPipe = Self.privatePipe()
        switch spec.output {
        case .log:
            process.standardOutput = log
        case .lines:
            process.standardOutput = outputPipe
            Self.feed(output, from: outputPipe.fileHandleForReading)
        }
        let inputPipe = Self.privatePipe()
        process.standardInput = inputPipe
        let input = StandardInput(inputPipe.fileHandleForWriting)
        let exitState = ExitState()
        process.terminationHandler = { finished in
            exitState.record(reason: finished.terminationReason, status: finished.terminationStatus)
            input.close()
        }
        do {
            try process.run()
        } catch {
            input.close()
            /* Process.run throws Cocoa errors; their text is the reason. */
            throw .launchFailed(name: spec.name, reason: String(describing: error))
        }
        try? log.close()
        try? inputPipe.fileHandleForReading.close()
        if case .lines = spec.output {
            try? outputPipe.fileHandleForWriting.close()
        }
        return ManagedProcess(
            name: spec.name, processIdentifier: process.processIdentifier, logFile: spec.logFile, output: output,
            exitState: exitState, input: input)
    }

    /// Writing to a counterpart that died must fail with an error the test can read, not end the test process
    /// with `SIGPIPE`. The first launch switches the signal off for the whole process.
    private static let ignoreBrokenPipes: Void = { _ = signal(SIGPIPE, SIG_IGN) }()

    /// A pipe whose two descriptors are close-on-exec in the test process.
    ///
    /// `Process` hands the child its end as standard input or output, which clears the flag on the child's copy,
    /// and closes every other descriptor in the child. A child started any other way (`posix_spawn` without
    /// `POSIX_SPAWN_CLOEXEC_DEFAULT`, `fork`) would inherit every descriptor without the flag, and one that held
    /// the write end of a lifeline would keep it from reaching end of file after the test process died.
    private static func privatePipe() -> Pipe {
        let pipe = Pipe()
        for handle in [pipe.fileHandleForReading, pipe.fileHandleForWriting] {
            _ = fcntl(handle.fileDescriptor, F_SETFD, FD_CLOEXEC)
        }
        return pipe
    }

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

    /// How many times the lifeline reader checks, 100 ms apart, whether the program ended after `SIGTERM`.
    private static let gracePolls = shutdownGrace.wholeMilliseconds / 100

    /// The wrapper of ES 1.13.1: `$0` is the program, the rest its arguments.
    ///
    /// The lifeline moves to descriptor 3 and standard input becomes the null device. The background reader
    /// (whose standard output is the null device, so it never holds a `ProcessOutput.lines` pipe open) waits for
    /// end of file on the lifeline, then resumes the program in case a test stopped it, sends it `SIGTERM` and,
    /// when it still runs after `shutdownGrace`, `SIGKILL`. The shell then replaces itself with the program, so
    /// `$$`, the pid the reader signals, is the program's.
    ///
    /// The program is not a background job of the shell: a non-interactive shell starts its background jobs with
    /// `SIGINT` ignored, which made a lifeline that closed while the server was still starting (before it
    /// installed its own handler) a no-op and left the server running for good. `SIGTERM` reaches a program
    /// that has not installed a handler yet as well (its default action ends it), even before the shell
    /// replaced itself, and `SIGKILL` ends a program that ignores it or hangs while shutting down.
    private static let lifelineScript = """
        exec 3<&0 </dev/null
        { cat <&3; kill -CONT $$ 2>/dev/null; kill -TERM $$ 2>/dev/null || exit 0
          n=0; while [ $n -lt \(gracePolls) ] && kill -0 $$ 2>/dev/null; do sleep 0.1; n=$((n + 1)); done
          kill -KILL $$ 2>/dev/null; } >/dev/null &
        exec "$0" "$@" 3<&-
        """

    /// Wraps a launched process.
    private init(
        name: String, processIdentifier: Int32, logFile: URL, output: LineBuffer, exitState: ExitState,
        input: StandardInput
    ) {
        self.name = name
        self.processIdentifier = processIdentifier
        self.logFile = logFile
        self.output = output
        self.exitState = exitState
        self.input = input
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
        try input.write(Data((line + "\n").utf8), to: name)
    }

    /// Closes standard input: the lifeline signal for wrapped processes and peers alike.
    package func closeInput() {
        input.close()
    }

    /// Waits for the process to end; `nil` when it is still running after `timeout`.
    ///
    /// Cancellation of the waiting task does not cut the wait short. The callers stop or kill the process and
    /// must see it gone before they give back what it held: a server stopped by a cancelled test (one past its
    /// time limit, one cancelled while the server started) would otherwise outlive its pool slot.
    package func waitForExit(timeout: Duration) async -> ProcessExit? {
        await exitState.wait(timeout: timeout)
    }

    /// The last `lines` lines of the log, for failure messages.
    package func logTail(lines: Int) -> String {
        guard let text = try? String(contentsOf: logFile, encoding: .utf8) else {
            return ""
        }
        return text.split(separator: "\n", omittingEmptySubsequences: false).suffix(lines).joined(separator: "\n")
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
        input: ProcessInput = .lifeline, output: ProcessOutput = .log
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

/// What a child process reads from standard input, and so what ties it to the test process.
package enum ProcessInput: Sendable, Equatable {
    /// Nothing (the null device); the process runs under the lifeline wrapper of ES 1.13.1, which ends it once
    /// the test process closes the lifeline or dies.
    case lifeline
    /// A pipe the harness writes command lines to; the process exits itself on end of file, which is its lifeline.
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

/// The write end of a child's standard-input pipe, until closed.
///
/// The termination handler closes it when the child exits, and `ManagedProcess.closeInput` when a test stops
/// the child; one lock serializes both with writes.
private final class StandardInput: Sendable {
    /// The open handle, `nil` once closed.
    private let handle: Mutex<FileHandle?>

    /// Holds `handle` until `close()`.
    init(_ handle: FileHandle) {
        self.handle = Mutex(handle)
    }

    /// Writes `data`; `name` names the process in failures.
    func write(_ data: Data, to name: String) throws(HarnessFailure) {
        try handle.withLock { handle throws(HarnessFailure) in
            guard let handle else {
                throw .transport(reason: "\(name) has no open standard input")
            }
            do {
                try handle.write(contentsOf: data)
            } catch {
                /* FileHandle.write throws Cocoa errors; their text is the reason. */
                throw .transport(reason: "writing to \(name): \(error)")
            }
        }
    }

    /// Closes the write end; a second call does nothing.
    func close() {
        handle.withLock { handle in
            try? handle?.close()
            handle = nil
        }
    }
}

/// The exit of a process, written by the termination handler and awaited by tests and stops.
private final class ExitState: Sendable {
    /// The recorded exit and the callers waiting for it.
    private let state = Mutex(ExitWatch())

    /// The exit once recorded.
    var value: ProcessExit? {
        state.withLock { $0.exit }
    }

    /// Records how the process ended and wakes every waiter.
    func record(reason: Process.TerminationReason, status: Int32) {
        let exit: ProcessExit =
            switch reason {
            case .exit: .exited(status)
            case .uncaughtSignal: .signaled(status)
            @unknown default: .exited(status)
            }
        let waiters = state.withLock { watch in
            watch.exit = exit
            defer { watch.waiters = [:] }
            return Array(watch.waiters.values)
        }
        for waiter in waiters {
            waiter.resume(returning: exit)
        }
    }

    /// The exit, waiting up to `timeout` for it; `nil` when none was recorded by then. The wait ignores
    /// cancellation of the calling task (see `ManagedProcess.waitForExit(timeout:)`).
    func wait(timeout: Duration) async -> ProcessExit? {
        let ticket = UUID()
        return await withCheckedContinuation { (continuation: CheckedContinuation<ProcessExit?, Never>) in
            let recorded = state.withLock { watch -> ProcessExit? in
                guard let exit = watch.exit else {
                    watch.waiters[ticket] = continuation
                    return nil
                }
                return exit
            }
            if let recorded {
                continuation.resume(returning: recorded)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(timeout.wholeMilliseconds)) {
                self.state.withLock { $0.waiters.removeValue(forKey: ticket) }?.resume(returning: nil)
            }
        }
    }
}

/// What `ExitState` guards.
private struct ExitWatch {
    /// The recorded exit; `nil` while the process runs.
    var exit: ProcessExit?
    /// Callers waiting for the exit, by ticket, so a timeout can take its own waiter out.
    var waiters: [UUID: CheckedContinuation<ProcessExit?, Never>] = [:]
}
