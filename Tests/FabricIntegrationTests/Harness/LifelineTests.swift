import Darwin
import FabricJSON
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricTestHarness

/// Acceptance tests of the lifelines (ES 1.13.1): whatever happens to a test (it crashes, its lifeline closes
/// while a server launches, a program it started ignores termination), the processes the harness started go with it.
@Suite(.scratchDirectory) struct LifelineTests {
    /// A child test process starts a server and two peers through the harness's own launch paths (the server under
    /// its lifeline wrapper through `TuwunelLauncher`, the peers on their command pipes through `PythonPeer`), reports
    /// every process they consist of (the server, its lifeline reader and the reader's `cat`, the peers) and kills
    /// itself with `SIGKILL`; every one of them then exits, which this process observes as kernel exit events. This is
    /// the lifeline's one real-kill test. The server is the readiness tests' stand-in and the peers the scripted peer,
    /// which start in milliseconds: what the kill proves is the harness's, and tuwunel's own end at a closed lifeline
    /// is `serverWhoseLifelineClosesAsItLaunchesIsGone`'s.
    @Test func crashedTestLeavesNoServerOrPeer() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "crashed-test")
        let standIn = try StandInServer.write(named: "stand-in-tuwunel", in: folder, script: StandInServer.answering(status: 200))
        let standInPath = standIn.path(percentEncoded: false)
        let serverPath = folder.appending(path: "server", directoryHint: .isDirectory).path(percentEncoded: false)

        // Act
        let result = await #expect(processExitsWith: .signal(SIGKILL), observing: [\.standardOutputContent, \.standardErrorContent]) {
            [standInPath = standInPath as String, serverPath = serverPath as String] in
            do {
                let started = try await CrashingChild.startServerAndPeers(
                    standIn: URL(filePath: standInPath, directoryHint: .notDirectory), directory: URL(filePath: serverPath, directoryHint: .isDirectory))
                CrashingChild.reportProcesses(of: started)
                withExtendedLifetime(started) {
                    CrashingChild.killItselfNow()
                }
            } catch {
                CrashingChild.report(failure: error)
                CrashingChild.killItselfNow()
            }
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        let processes = CrashingChild.processes(in: output) ?? []
        let exited = await ProcessExitWatch.exits(of: processes)

        // Assert
        let childErrors = String(decoding: (result?.standardErrorContent ?? []).suffix(2000), as: UTF8.self)
        #expect(CrashingChild.phases(in: output).isEmpty, "the child failed to start: \(CrashingChild.phases(in: output))")
        #expect(processes.count >= 4, "processes before the crash: \(processes); the child's standard error ends: \(childErrors)")
        #expect(exited == Set(processes))
    }

    /// A tuwunel whose lifeline closes the moment it was launched, before it handles any signal, is gone: the
    /// lifeline's signal must not be one that a program started as a background job of a shell ignores. It ends
    /// by `SIGTERM` (before its handler is installed), by its own shutdown, or by `SIGKILL` when that shutdown
    /// outlasts the grace period on an overloaded machine.
    @Test func serverWhoseLifelineClosesAsItLaunchesIsGone() async throws {
        // Arrange
        let folder = try LeftoverProcesses.freshFolder("lifeline-launch")
        let configuration = folder.appending(path: "tuwunel.toml", directoryHint: .notDirectory)
        try CrashingChild.minimalConfiguration(database: folder.appending(path: "db", directoryHint: .isDirectory))
            .write(to: configuration, atomically: true, encoding: .utf8)
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "tuwunel", executable: HarnessEnvironment.current.tuwunel,
                arguments: ["-c", configuration.path(percentEncoded: false)],
                logFile: folder.appending(path: "tuwunel.log", directoryHint: .notDirectory), input: .lifeline))

        // Act
        process.closeInput()
        let exit = await process.exited()
        let servers = LeftoverProcesses.servers(in: folder)
        LeftoverProcesses.discard(folder, when: servers.isEmpty)

        // Assert
        #expect(
            [.signaled(SIGTERM), .exited(0), .signaled(SIGKILL)].contains(exit), "exit: \(String(describing: exit))")
        #expect(servers.isEmpty)
    }

    /// A program that ignores `SIGTERM` and `SIGINT` is ended with `SIGKILL` once its lifeline closes. The program runs
    /// with no grace, so the wrapper escalates at once instead of after the production grace; the default spec's grace
    /// is checked where the wrapper is rendered (`ProcessIOTests`).
    @Test func programIgnoringTerminationEndsWithSigkillOnceItsLifelineCloses() async throws {
        // Arrange
        let folder = try LeftoverProcesses.freshFolder("lifeline-stubborn")
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "stubborn", executable: URL(filePath: "/bin/sh"),
                arguments: ["-c", "trap '' TERM INT; echo ready; exec sleep 86400"],
                logFile: folder.appending(path: "stubborn.log", directoryHint: .notDirectory), input: .lifeline,
                output: .lines, lifelineGrace: .immediate))
        let ready = await process.output.firstLine { $0 == "ready" }

        // Act
        process.closeInput()
        let exit = await process.exited()
        LeftoverProcesses.discard(folder, when: true)

        // Assert
        #expect(ready == .found("ready"))
        #expect(exit == .signaled(SIGKILL))
    }

    /// A process started with the default input (no commands to read) runs under the lifeline as well, so it ends
    /// once its lifeline closes instead of running until someone kills it.
    @Test func processStartedWithTheDefaultInputEndsOnceItsLifelineCloses() async throws {
        // Arrange
        let folder = try LeftoverProcesses.freshFolder("lifeline-default")
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "ticker", executable: URL(filePath: "/bin/sh"),
                arguments: ["-c", "echo ready; exec sleep 86400"],
                logFile: folder.appending(path: "ticker.log", directoryHint: .notDirectory), output: .lines))
        let ready = await process.output.firstLine { $0 == "ready" }

        // Act
        process.closeInput()
        let exit = await process.exited()
        LeftoverProcesses.discard(folder, when: true)

        // Assert
        #expect(ready == .found("ready"))
        #expect(exit == .signaled(SIGTERM))
    }

    /// A start whose task is cancelled at any step of `TuwunelInstance.start` (slot taken, database cloned, server
    /// launched, listening, answered) ends at that step with `cancelled`: it reports no later step, a launched server
    /// has exited by the time the slot goes back, and the pool holds no slot afterwards. The server is the readiness
    /// tests' stand-in on a database folder of the test, and the slot comes from a pool of the test's own, so no case
    /// waits for the shared pool or builds a template; each case stops the start at its step through the start's phase
    /// observer instead of after a pause.
    @Test(arguments: StartStop.allCases)
    func startCancelledAtEachPhaseLeavesNoServer(at stop: StartStop) async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "cancelled-start")
        let standIn = try StandInServer.write(named: "stand-in-tuwunel", in: folder, script: StandInServer.answering(status: 200))
        let database = folder.appending(path: "prebuilt-db", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: database, withIntermediateDirectories: true)
        let environment = StandInServer.environment(executable: standIn)
        let pool = HarnessPool(environment: environment)
        let variant = InstanceVariant(suite: "cancelled-start", configuration: .init(database: .prebuilt(database)))
        let gate = StartGate(stoppingAt: stop)
        let observer = gate.observer
        let start = Task {
            try await TuwunelInstance.start(variant, using: nil, pool: pool, environment: environment, phases: observer)
        }
        await gate.held()

        // Act
        start.cancel()
        gate.resume()
        let outcome = await start.result
        let heldSlots = await pool.heldSlots

        // Assert
        let order = StartStop.allCases.map(\.rawValue)
        let expectedSteps = Array(order.prefix { $0 != stop.rawValue }) + [stop.rawValue, "slotReturned"]
        guard case .failure(let error) = outcome, case .cancelled? = error as? HarnessFailure else {
            Issue.record("expected the start to end cancelled, got \(outcome)")
            if case .success(let instance) = outcome {
                await instance.stop()
            }
            return
        }
        #expect(gate.steps == expectedSteps)
        #expect(gate.serverExitAtSlotReturn == (stop.serverRuns ? .signaled(SIGTERM) : nil))
        #expect(heldSlots == 0)
    }

    /// Closing the lifeline ends the process whatever state it is in, and with it every process the wrapper started
    /// (its lifeline reader and the reader's `cat`): a wrapper held before it replaced itself with the program, a
    /// program held before it installed its signal handlers, a program with a `SIGTERM` handler stopped with `SIGSTOP`
    /// (which only the wrapper's `SIGCONT` lets run its handler before the `SIGKILL` after the grace), and a commands
    /// peer at the end of its input. Each state is reached as an event (the process printed the line it prints just
    /// before it blocks on a named pipe nobody writes to, or the kernel reported it stopped), not after a pause, and
    /// the processes are counted once the reader has forked its `cat` (a kernel event too); a program that never got
    /// past the pipe shows it by the marker file it would have written. The real kill of a whole test
    /// process is `crashedTestLeavesNoServerOrPeer`'s, and a program that ignores termination is
    /// `programIgnoringTerminationEndsWithSigkillOnceItsLifelineCloses`'s.
    @Test(arguments: LifelineState.allCases)
    func lifelineClosedInEachStateOfAProcessEndsItAndEverythingItStarted(in state: LifelineState) async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "lifeline-\(state.rawValue)")
        let pipe = try await NamedPipe.make(named: "gate", in: folder)
        let marker = folder.appending(path: "program-ran", directoryHint: .notDirectory)
        let process = try ManagedProcess.launch(state.spec(in: folder, pipe: pipe, marker: marker))
        try await state.reach(process)
        let started = try await LeftoverProcesses.lifelineTree(of: process.processIdentifier)

        // Act
        process.closeInput()
        let exit = await process.exited()
        let gone = await ProcessExitWatch.exits(of: started)

        // Assert
        #expect(exit == state.expectedExit)
        #expect(gone == Set(started))
        #expect(started.count == state.expectedProcesses)
        #expect(FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)) == false)
    }
}

/// A state a process is in when its lifeline closes, for `lifelineClosedInEachStateOfAProcessEndsItAndEverythingItStarted`.
enum LifelineState: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// The wrapper started its reader and waits at its exec gate; the program never ran.
    case wrapperBeforeExec
    /// The program runs and waits on a pipe before it installs a handler that would ignore `SIGTERM`.
    case programBeforeItsHandlers
    /// The program, which handles `SIGTERM` by exiting with `stoppedProgramStatus`, was stopped with `SIGSTOP` while
    /// blocked on a pipe. A stopped process keeps a handled signal pending until it runs again, so it exits with that
    /// status only when the wrapper resumes it before its `SIGTERM`; without the resume it stays stopped until the
    /// `SIGKILL` after the grace. It is stopped where it blocks, not while it might still be replacing itself with
    /// another program: a run where the stop went to a program in the middle of an `exec` never saw the kernel report
    /// it stopped.
    case stoppedProgram
    /// A peer on its command pipe, whose lifeline is the end of its input.
    case commandsPeer

    /// The test case's name.
    var testDescription: String { rawValue }

    /// How the process ends.
    var expectedExit: ProcessExit {
        switch self {
        case .wrapperBeforeExec, .programBeforeItsHandlers: .signaled(SIGTERM)
        case .stoppedProgram: .exited(Self.stoppedProgramStatus)
        case .commandsPeer: .exited(0)
        }
    }

    /// The status the stopped program's `SIGTERM` handler exits with.
    static let stoppedProgramStatus: Int32 = 7

    /// How many processes the state consists of: the program (or the wrapper) with its reader subshell and the reader's
    /// `cat`, or the peer alone.
    var expectedProcesses: Int {
        switch self {
        case .wrapperBeforeExec, .programBeforeItsHandlers, .stoppedProgram: 3
        case .commandsPeer: 1
        }
    }

    /// The process to launch for the state, its log in `folder`; a program that runs writes `marker` only past the
    /// point the state holds it before.
    func spec(in folder: URL, pipe: NamedPipe, marker: URL) -> ProcessSpec {
        let log = folder.appending(path: "\(rawValue).log", directoryHint: .notDirectory)
        let touch = "touch '\(marker.path(percentEncoded: false))'"
        let shell = URL(filePath: "/bin/sh")
        switch self {
        case .wrapperBeforeExec:
            return ProcessSpec(
                name: rawValue, executable: shell, arguments: ["-c", "\(touch); exec sleep 86400"], logFile: log, output: .lines,
                execGate: .fifo(pipe.location))
        case .programBeforeItsHandlers:
            return ProcessSpec(
                name: rawValue, executable: shell,
                arguments: ["-c", "echo \(Self.blockedLine); read _ < \(pipe.quoted); trap '' TERM; \(touch); exec sleep 86400"],
                logFile: log, output: .lines)
        case .stoppedProgram:
            return ProcessSpec(
                name: rawValue, executable: shell,
                arguments: [
                    "-c", "trap 'exit \(Self.stoppedProgramStatus)' TERM; echo \(Self.blockedLine); read _ < \(pipe.quoted); \(touch)"
                ],
                logFile: log, output: .lines)
        case .commandsPeer:
            let environment = HarnessEnvironment.current
            return ProcessSpec(
                name: rawValue, executable: environment.python,
                arguments: ["-u", environment.peersDirectory.appending(path: "harness/scripted_peer.py").path(percentEncoded: false)],
                environment: ["PYTHONDONTWRITEBYTECODE": "1"], logFile: log, input: .commands, output: .lines)
        }
    }

    /// The line a program of the test prints just before it blocks.
    static let blockedLine = "blocking"

    /// Brings `process` into the state.
    func reach(_ process: ManagedProcess) async throws {
        switch self {
        case .wrapperBeforeExec:
            try await Self.awaitLine(ExecGate.announcement, of: process)
        case .programBeforeItsHandlers:
            try await Self.awaitLine(Self.blockedLine, of: process)
        case .stoppedProgram:
            try await Self.awaitLine(Self.blockedLine, of: process)
            try await ProcessController(process: process).stop()
        case .commandsPeer:
            _ = try await JSONLinePeer(process: process).send("echo", ["ready": true])
        }
    }

    /// Waits for `line` on the output of `process`; fails with the exit when the output ends first.
    private static func awaitLine(_ line: String, of process: ManagedProcess) async throws {
        guard await process.output.firstLine(where: { $0 == line }) == .found(line) else {
            throw LifelineStateFailure.endedEarly(await process.exited())
        }
    }
}

/// Why a lifeline state was not reached.
enum LifelineStateFailure: Error {
    /// The process ended before it reached the state.
    case endedEarly(ProcessExit)
    /// `mkfifo` failed with this output.
    case pipeUnmade(String)
    /// A child of the process (its lifeline reader) ended or could not be watched before it started a child.
    case readerWithoutChild(ForkOutcome)
}
