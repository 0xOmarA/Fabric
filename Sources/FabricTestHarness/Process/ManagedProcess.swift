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
/// running after the spec's `LifelineGrace`, `SIGKILL`.
///
/// The write end of the lifeline is held only here: it is close-on-exec, so no child the test process starts in
/// any other way inherits it and keeps it open, and the kernel closes it when the test process dies, whatever the
/// cause. It is also closed as soon as the process exits, which ends the wrapper's reader at once.
///
/// Nothing here polls or has a deadline (ES 1.13.1): output arrives as lines (`output`, `lines`) the moment the
/// process writes them, and `exited()` resumes when the kernel reports the exit. A wait that never ends is a hang,
/// which the runner's no-progress watchdog reports with what it was waiting for (the exit waits are registered in
/// `PendingWaits`).
package final class ManagedProcess: Sendable {
    /// A short name for failures and logs (`tuwunel`, `nio-peer`).
    package let name: String
    /// The operating-system process identifier of the program (the lifeline wrapper replaces itself with it).
    package let processIdentifier: Int32
    /// The file that receives standard error (and standard output for `ProcessOutput.log`).
    package let logFile: URL
    /// Lines of standard output for `ProcessOutput.lines`, of the whole log for `ProcessOutput.watchedLog`; empty
    /// and already ended for `ProcessOutput.log`.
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
            process.arguments =
                ["-c", Self.lifelineScript(grace: spec.lifelineGrace, gate: spec.execGate), spec.executable.path()] + spec.arguments
        case .commands:
            process.executableURL = spec.executable
            process.arguments = spec.arguments
        }
        process.environment = spec.childEnvironment(inheriting: ProcessInfo.processInfo.environment)
        process.standardError = log
        let output = LineBuffer()
        let outputPipe = Self.privatePipe()
        let follower: LogFollower?
        switch spec.output {
        case .log:
            process.standardOutput = log
            follower = nil
            /* No line ever arrives, so a wait for one ends at once instead of never. */
            output.close()
        case .lines:
            process.standardOutput = outputPipe
            Self.feed(output, from: outputPipe.fileHandleForReading)
            follower = nil
        case .watchedLog:
            process.standardOutput = log
            follower = try LogFollower(file: spec.logFile, into: output)
        }
        let inputPipe = Self.privatePipe()
        process.standardInput = inputPipe
        let input = StandardInput(inputPipe.fileHandleForWriting)
        let exitState = ExitState()
        process.terminationHandler = { finished in
            follower?.finish()
            exitState.record(reason: finished.terminationReason, status: finished.terminationStatus)
            input.close()
        }
        do {
            try process.run()
        } catch {
            input.close()
            follower?.finish()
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

    /// The wrapper of ES 1.13.1 for a program given `grace` after `SIGTERM`: `$0` is the program, the rest its
    /// arguments.
    ///
    /// The lifeline moves to descriptor 3 and standard input becomes the null device. The background reader
    /// (whose standard output is the null device, so it never holds a `ProcessOutput.lines` pipe open) waits for
    /// end of file on the lifeline, then resumes the program in case a test stopped it, sends it `SIGTERM` and,
    /// when it still runs after `grace.polls` checks 100 ms apart, `SIGKILL`. The shell then replaces itself with
    /// the program, so `$$`, the pid the reader signals, is the program's.
    ///
    /// The program is not a background job of the shell: a non-interactive shell starts its background jobs with
    /// `SIGINT` ignored, which made a lifeline that closed while the server was still starting (before it
    /// installed its own handler) a no-op and left the server running for good. `SIGTERM` reaches a program
    /// that has not installed a handler yet as well (its default action ends it), even before the shell
    /// replaced itself, and `SIGKILL` ends a program that ignores it or hangs while shutting down.
    ///
    /// A `gate` other than `ExecGate.open` makes the wrapper wait between starting its reader and replacing itself:
    /// the state a test process that dies right after a launch leaves behind, which a lifeline self-test reaches on
    /// purpose instead of by a timed kill.
    package static func lifelineScript(grace: LifelineGrace, gate: ExecGate = .open) -> String {
        """
        exec 3<&0 </dev/null
        { cat <&3; kill -CONT $$ 2>/dev/null; kill -TERM $$ 2>/dev/null || exit 0
          n=0; while [ $n -lt \(grace.polls) ] && kill -0 $$ 2>/dev/null; do sleep 0.1; n=$((n + 1)); done
          kill -KILL $$ 2>/dev/null; } >/dev/null &
        \(gate.wait)exec "$0" "$@" 3<&-
        """
    }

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

    /// The process's output lines as an asynchronous sequence: every line from the first one on, then each new one
    /// as it arrives, finishing at the end of the output (see `ProcessOutput` for which output that is). Each read
    /// of the property is a sequence of its own.
    package var lines: AsyncStream<String> {
        output.stream()
    }

    /// Waits for the process to end and returns how it ended; there is no deadline (ES 1.13.1).
    ///
    /// Cancellation of the waiting task does not cut the wait short. The callers stop or kill the process and
    /// must see it gone before they give back what it held: a server stopped by a cancelled test (one cancelled
    /// while the server started) would otherwise outlive its pool slot. Every process the harness starts does end
    /// once its lifeline closes: a peer exits at the end of its input, and the wrapper of any other program sends
    /// `SIGKILL` after its grace. The wait is a pending wait of the test ("<name> to exit"), so one that never
    /// ends is named in the runner's hang report.
    package func exited() async -> ProcessExit {
        await PendingWaits.shared.awaiting("\(name) to exit") { await exitState.wait() }
    }

    /// Waits for the process to end, as a step of a test rather than of a cleanup: the exit is expected but not
    /// certain (a host that should leave on its own, a child that should reach its crash point), so cancellation of
    /// the waiting task ends the wait with `HarnessFailure.cancelled`. There is no deadline: an exit that never comes
    /// is a hang, which the runner's no-progress watchdog reports with this pending wait ("<name> to exit").
    package func waitForExit() async throws(HarnessFailure) -> ProcessExit {
        guard let exit = await PendingWaits.shared.awaiting("\(name) to exit", { await exitState.wait(unlessCancelled: ()) }) else {
            throw .cancelled(what: "\(name) to exit")
        }
        return exit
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
    /// How long the lifeline wrapper of a `ProcessInput.lifeline` process waits after `SIGTERM` before `SIGKILL`.
    package var lifelineGrace: LifelineGrace
    /// Whether the lifeline wrapper of a `ProcessInput.lifeline` process waits before it replaces itself with the
    /// program; `open` for every process but the lifeline self-tests'.
    package var execGate: ExecGate

    /// A spec; `input` and `output` default to the quietest choices, the grace to the production one and the exec
    /// gate to none.
    package init(
        name: String, executable: URL, arguments: [String] = [], environment: [String: String] = [:], logFile: URL,
        input: ProcessInput = .lifeline, output: ProcessOutput = .log, lifelineGrace: LifelineGrace = .standard,
        execGate: ExecGate = .open
    ) {
        self.name = name
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.logFile = logFile
        self.input = input
        self.output = output
        self.lifelineGrace = lifelineGrace
        self.execGate = execGate
    }

    /// The environment the process starts with: all of `parent` (the test process's), so the run's settings such as
    /// `FABRIC_SIGNPOSTS=off` reach every host and peer, with `environment` added over it.
    package func childEnvironment(inheriting parent: [String: String]) -> [String: String] {
        parent.merging(environment) { _, new in new }
    }
}

/// A pause of the lifeline wrapper between starting its reader and replacing itself with the program.
///
/// A test process that dies right after a launch leaves a wrapper that has not run the program yet; the lifeline must
/// end that wrapper too. The self-test of that state holds the wrapper at a named pipe nobody writes to: the wrapper
/// prints `announcement` on its standard output, then blocks reading the pipe, so the program never runs; the test
/// waits for the line and closes the lifeline.
package enum ExecGate: Sendable, Equatable {
    /// No pause: the wrapper replaces itself at once (every process but the lifeline self-tests').
    case open
    /// The wrapper prints `announcement`, then reads one line from the named pipe at this location before it replaces
    /// itself.
    case fifo(URL)

    /// The line a wrapper at a `fifo` gate prints before it blocks there.
    package static let announcement = "lifeline-exec-gate"

    /// The shell lines of the pause, ending in a line break; empty for `open`.
    var wait: String {
        switch self {
        case .open:
            return ""
        case .fifo(let location):
            let quoted = location.path(percentEncoded: false).replacingOccurrences(of: "'", with: "'\\''")
            return "echo \(Self.announcement); read _ < '\(quoted)'\n"
        }
    }
}

/// How long a wrapped program may take to shut down after its lifeline closed and the wrapper sent `SIGTERM`.
///
/// The wrapper checks every 100 ms whether the program ended and sends `SIGKILL` after the last check. The standard
/// grace is what every server and tool gets; a self-test of the escalation uses `immediate`, so it proves the
/// `SIGKILL` without waiting out five seconds of real time.
package enum LifelineGrace: Sendable, Equatable {
    /// Five seconds: a server finishes its shutdown, one that hangs in it is killed.
    case standard
    /// No wait: `SIGKILL` follows `SIGTERM` at once.
    case immediate

    /// The number of 100 ms checks the wrapper makes before it sends `SIGKILL`.
    package var polls: Int {
        switch self {
        case .standard: 50
        case .immediate: 0
        }
    }

    /// The grace as a duration, for documentation and failure messages.
    package var duration: Duration {
        .milliseconds(polls * 100)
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
    /// Into the log file next to standard error, which the harness follows as it grows (a kernel write event per
    /// append, no polling) and splits into the process's `LineBuffer` up to the process's exit: how a server whose
    /// readiness is a log line is watched while it keeps writing its own log file, and so keeps holding it open.
    case watchedLog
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
            waiter.resume(with: exit)
        }
    }

    /// The exit, waiting for it as long as it takes. The wait ignores cancellation of the calling task (see
    /// `ManagedProcess.exited()`).
    func wait() async -> ProcessExit {
        await withCheckedContinuation { (continuation: CheckedContinuation<ProcessExit, Never>) in
            let recorded = state.withLock { watch -> ProcessExit? in
                guard let exit = watch.exit else {
                    watch.waiters[UUID()] = .certain(continuation)
                    return nil
                }
                return exit
            }
            if let recorded {
                continuation.resume(returning: recorded)
            }
        }
    }

    /// The exit, or `nil` when the calling task is cancelled before it comes (see `ManagedProcess.waitForExit()`).
    /// The unnamed argument only tells this overload apart.
    func wait(unlessCancelled: Void) async -> ProcessExit? {
        let ticket = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<ProcessExit?, Never>) in
                let ready = state.withLock { watch -> ExitWait in
                    if let exit = watch.exit {
                        return .recorded(exit)
                    }
                    guard !Task.isCancelled else {
                        return .cancelled
                    }
                    watch.waiters[ticket] = .cancellable(continuation)
                    return .waiting
                }
                switch ready {
                case .recorded(let exit): continuation.resume(returning: exit)
                case .cancelled: continuation.resume(returning: nil)
                case .waiting: break
                }
            }
        } onCancel: {
            if case .cancellable(let continuation) = state.withLock({ $0.waiters.removeValue(forKey: ticket) }) {
                continuation.resume(returning: nil)
            }
        }
    }
}

/// Where a cancellable registration with `ExitState` stands.
private enum ExitWait {
    /// The exit was already recorded.
    case recorded(ProcessExit)
    /// The task was cancelled before the exit came.
    case cancelled
    /// The continuation waits for the exit.
    case waiting
}

/// A caller waiting for an exit.
private enum ExitWaiter {
    /// One that waits whatever happens to its task (`ExitState.wait()`).
    case certain(CheckedContinuation<ProcessExit, Never>)
    /// One that a cancellation of its task resumes with `nil` (`ExitState.wait(unlessCancelled:)`).
    case cancellable(CheckedContinuation<ProcessExit?, Never>)

    /// Resumes the caller with `exit`.
    func resume(with exit: ProcessExit) {
        switch self {
        case .certain(let continuation): continuation.resume(returning: exit)
        case .cancellable(let continuation): continuation.resume(returning: exit)
        }
    }
}

/// What `ExitState` guards.
private struct ExitWatch {
    /// The recorded exit; `nil` while the process runs.
    var exit: ProcessExit?
    /// Callers waiting for the exit, by ticket, so a cancelled wait can take its own waiter out.
    var waiters: [UUID: ExitWaiter] = [:]
}

/// Follows a log file that a child process appends to and splits what it appends into a `LineBuffer`
/// (`ProcessOutput.watchedLog`).
///
/// A file-system event source on a read handle of the log fires on every append; each event reads whatever the
/// file grew by, and one read right after the source is registered takes what came before. The process's exit ends the following: one last read takes what the process wrote before it
/// ended, then the buffer closes. All reads run on one serial queue, so lines arrive in file order and the last
/// read comes after every earlier one.
private final class LogFollower: Sendable {
    /// The queue every read runs on.
    private let queue: DispatchQueue
    /// The read handle of the log, at the offset of the next unread byte.
    private let reader: FileHandle
    /// The event source on `reader`.
    private let source: any DispatchSourceFileSystemObject
    /// Where the lines go.
    private let output: LineBuffer

    /// Starts following `file` (which exists, empty) into `output`.
    init(file: URL, into output: LineBuffer) throws(HarnessFailure) {
        do {
            reader = try FileHandle(forReadingFrom: file)
        } catch {
            /* FileHandle only throws Cocoa errors; their text is the reason. */
            throw .fileSystem(operation: "follow log", path: file.path(), reason: String(describing: error))
        }
        _ = fcntl(reader.fileDescriptor, F_SETFD, FD_CLOEXEC)
        self.output = output
        queue = DispatchQueue(label: "FabricTestHarness.LogFollower")
        source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: reader.fileDescriptor, eventMask: [.extend, .write], queue: queue)
        let reader = reader
        source.setEventHandler { Self.read(reader, into: output) }
        /* The kernel event is registered on the queue some time after `activate`; what was appended before that
           produces no event, so the first read runs once the registration is in place. */
        source.setRegistrationHandler { Self.read(reader, into: output) }
        source.activate()
    }

    /// Reads what the process wrote last and closes the stream; called once the process exited.
    func finish() {
        queue.sync {
            guard !source.isCancelled else {
                return
            }
            Self.read(reader, into: output)
            source.cancel()
            try? reader.close()
            output.close()
        }
    }

    /// Appends everything `reader` has not read yet to `output`.
    private static func read(_ reader: FileHandle, into output: LineBuffer) {
        guard let data = try? reader.readToEnd(), !data.isEmpty else {
            return
        }
        output.append(data)
    }
}
