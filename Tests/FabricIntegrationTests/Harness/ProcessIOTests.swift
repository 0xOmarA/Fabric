import Darwin
import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricTestHarness

/// Tests of the harness's event-driven process I/O (ES 1.13.1): output lines and exits are awaited as events, a
/// server's readiness is its listening line plus exactly one `/versions` request, template clones and short tools
/// spawn nothing they do not need, and the exit and readiness waits are pending waits of their test (`PendingWaits`),
/// so a hang report names them. The processes are stand-ins that print only what the test hands them, so no outcome
/// depends on how fast the machine is.
@Suite(.scratchDirectory) struct ProcessIOTests {
    /// `cat` reading commands: each line the test writes comes back as one output line, on demand.
    private static func echo(named name: String, output: ProcessOutput) throws -> ManagedProcess {
        let folder = try TestScratch.newFolder(named: name)
        return try ManagedProcess.launch(
            ProcessSpec(
                name: name, executable: URL(filePath: "/bin/cat"), logFile: folder.appending(path: "\(name).log"),
                input: .commands, output: output))
    }

    /// Each line written to an echoing process is awaited as it comes back, the exit is awaited once its input
    /// closed, and the line stream holds exactly what was echoed.
    @Test func echoedLinesArriveOnDemandAndTheExitIsAwaited() async throws {
        // Arrange
        let process = try Self.echo(named: "echo-lines", output: .lines)

        // Act
        try process.send(line: "one")
        let first = await process.output.firstLine { $0 == "one" }
        try process.send(line: "two")
        let second = await process.output.firstLine(from: 1) { _ in true }
        process.closeInput()
        let exit = await process.exited()
        var streamed: [String] = []
        for await line in process.lines {
            streamed.append(line)
        }

        // Assert
        #expect(first == .found("one"))
        #expect(second == .found("two"))
        #expect(exit == .exited(0))
        #expect(streamed == ["one", "two"])
    }

    /// A test step's wait for an exit ends with `HarnessFailure.cancelled` when its task is cancelled, while a cleanup's
    /// wait for the same process still ends with the exit once it comes.
    @Test func exitWaitOfATestStepEndsOnCancellationAndTheCleanupWaitGetsTheExit() async throws {
        // Arrange
        let process = try Self.echo(named: "echo-exit", output: .lines)
        let step = Task { try await process.waitForExit() }

        // Act
        step.cancel()
        let failure = await #expect(throws: HarnessFailure.self) { _ = try await step.value }
        process.closeInput()
        let exit = await process.exited()

        // Assert
        #expect(failure == .cancelled(what: "echo-exit to exit"))
        #expect(exit == .exited(0))
    }

    /// A watched log delivers each line the process appends to its log file as a line event, keeps the file as the
    /// log, and ends its line stream at the exit, so a wait for a line that never came ends instead of hanging.
    @Test func watchedLogDeliversAppendedLinesAndEndsAtTheExit() async throws {
        // Arrange
        let process = try Self.echo(named: "echo-log", output: .watchedLog)

        // Act
        try process.send(line: #"INFO Listening on ["tcp:127.0.0.1:4242"]"#)
        let listening = await process.output.firstLine { $0.contains("Listening on") }
        process.closeInput()
        let exit = await process.exited()
        let missing = await process.output.firstLine { $0.contains("never logged") }

        // Assert
        #expect(listening == .found(#"INFO Listening on ["tcp:127.0.0.1:4242"]"#))
        #expect(exit == .exited(0))
        #expect(missing == .ended)
        #expect(process.logTail(lines: 5).contains("Listening on"))
    }

    /// The default spec gives a wrapped program the production grace, which the wrapper renders as fifty 100 ms
    /// checks before `SIGKILL`; the immediate grace renders none.
    @Test func defaultSpecRendersTheProductionGraceAsFiftyChecks() throws {
        // Arrange
        let spec = ProcessSpec(
            name: "any", executable: URL(filePath: "/usr/bin/true"), logFile: try TestScratch.newFolder(named: "grace").appending(path: "any.log"))

        // Act
        let standard = ManagedProcess.lifelineScript(grace: spec.lifelineGrace)
        let immediate = ManagedProcess.lifelineScript(grace: .immediate)

        // Assert
        #expect(spec.lifelineGrace == .standard)
        #expect(LifelineGrace.standard.duration == .seconds(5))
        #expect(standard.contains("while [ $n -lt 50 ]"))
        #expect(immediate.contains("while [ $n -lt 0 ]"))
    }

    /// A short tool's status and both of its streams come back once it exited, also when it writes far more than a
    /// pipe holds before it reads its input.
    @Test func commandRunnerReturnsStatusAndBothStreamsOfAToolThatWritesBeforeReading() async throws {
        // Arrange
        let script = "head -c 200000 /dev/zero | tr '\\0' a; cat >&2; exit 3"

        // Act
        let output = try await CommandRunner.run("/bin/sh", ["-c", script], input: Data("from the input".utf8))

        // Assert
        #expect(output.status == 3)
        #expect(output.standardOutput == String(repeating: "a", count: 200_000))
        #expect(output.standardError == "from the input")
    }

    /// A template clone copies the whole folder tree in one call and refuses a destination that exists, naming it.
    @Test func templateCloneCopiesTheTreeAndRefusesAnExistingDestination() throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "clone")
        let source = folder.appending(path: "template/db", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: source.appending(path: "nested"), withIntermediateDirectories: true)
        try Data("rocks".utf8).write(to: source.appending(path: "nested/CURRENT"))
        let destination = folder.appending(path: "instance-db", directoryHint: .isDirectory)

        // Act
        try TemplateBuilder.clone(source, to: destination)
        let again = #expect(throws: HarnessFailure.self) { try TemplateBuilder.clone(source, to: destination) }

        // Assert
        #expect(try Data(contentsOf: destination.appending(path: "nested/CURRENT")) == Data("rocks".utf8))
        guard case .fileSystem(let operation, _, let reason) = again else {
            Issue.record("expected a file-system failure, got \(String(describing: again))")
            return
        }
        #expect(operation.contains("instance-db"))
        #expect(reason.contains("errno \(EEXIST)"))
    }

    /// The kernel's process table answers for this process and for a pid that is not in use.
    @Test func processStatusReadsTheKernelTableWithoutATool() {
        // Arrange
        let own = getpid()

        // Act
        let running = ProcessStatus.of(own)
        let unused = ProcessStatus.of(Int32.max)

        // Assert
        #expect(running == .running)
        #expect(unused == .gone)
    }

    /// A server that logs its listening line is asked for `/versions` exactly once and is then ready on the port it
    /// logged; a server that exits before it listens fails the start with its exit and log.
    @Test func readinessIsTheListeningLineAndOneVersionsRequest() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "readiness")
        let standIn = try StandInServer.write(named: "fake-ok", in: folder, script: StandInServer.answering(status: 200))
        let launcher = StandInServer.launcher(executable: standIn)

        // Act
        let running = try await launcher.start(
            configuration: ServerConfiguration(), directory: folder.appending(path: "server"), registrationToken: "t")
        await TuwunelLauncher.terminate(running.process)
        let requests = running.process.logTail(lines: 50).split(separator: "\n").filter { $0.hasPrefix("REQUEST ") }

        // Assert
        #expect(requests == ["REQUEST GET /_matrix/client/versions"])
        #expect(running.baseURL.port.map { $0 > 0 } == true)
    }

    /// Probes of the stand-in's port as local processes send each new loopback port, one from Node's `fetch` naming the
    /// stand-in's own address and one naming `localhost` without Fetch metadata, are answered 421 and logged as strays,
    /// never as requests the harness made. The probes ask for paths of their own, so a real probe of `GET /` cannot
    /// change them.
    @Test func standInAnswersStrayProbesApartFromTheHarnessRequests() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "stray")
        let standIn = try StandInServer.write(named: "fake-probed", in: folder, script: StandInServer.answering(status: 200))
        let launcher = StandInServer.launcher(executable: standIn)
        let running = try await launcher.start(
            configuration: ServerConfiguration(), directory: folder.appending(path: "server"), registrationToken: "t")
        let port = try #require(running.baseURL.port)

        // Act
        let fetched = await StrayRequest.send(
            path: "/fetch-probe", authority: "127.0.0.1:\(port)", headers: StrayRequest.nodeFetch, to: running.baseURL)
        let named = await StrayRequest.send(path: "/named-probe", authority: "localhost:\(port)", to: running.baseURL)
        await TuwunelLauncher.terminate(running.process)
        let lines = running.process.logTail(lines: 50).split(separator: "\n")

        // Assert
        #expect(fetched == .answered(status: 421))
        #expect(named == .answered(status: 421))
        #expect(lines.filter { $0.hasPrefix("REQUEST ") } == ["REQUEST GET /_matrix/client/versions"])
        #expect(lines.filter { $0.hasSuffix("-probe") } == ["STRAY GET /fetch-probe", "STRAY GET /named-probe"])
    }

    /// A `/versions` answer other than 200 after the listening line fails the start at once, after that one request:
    /// readiness is never retried.
    @Test func versionsAnswerOtherThanOkFailsTheStartAfterOneRequest() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "not-ready")
        let standIn = try StandInServer.write(named: "fake-503", in: folder, script: StandInServer.answering(status: 503))
        let launcher = StandInServer.launcher(executable: standIn)

        // Act
        let failure = await #expect(throws: HarnessFailure.self) {
            _ = try await launcher.start(
                configuration: ServerConfiguration(), directory: folder.appending(path: "server"), registrationToken: "t")
        }

        // Assert
        guard case .notReady(_, let reason, let tail) = failure else {
            Issue.record("expected notReady, got \(String(describing: failure))")
            return
        }
        #expect(reason.contains("503"))
        #expect(tail.split(separator: "\n").filter { $0.hasPrefix("REQUEST ") } == ["REQUEST GET /_matrix/client/versions"])
    }

    /// A server that exits before its listening line fails the start with its own exit and log, at its exit.
    @Test func serverExitingBeforeItListensFailsTheStartWithItsExitAndLog() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "early-exit")
        let standIn = try StandInServer.write(named: "fake-exit", in: folder, script: "echo 'fatal: no database' >&2\nexit 4")
        let launcher = StandInServer.launcher(executable: standIn)

        // Act
        let failure = await #expect(throws: HarnessFailure.self) {
            _ = try await launcher.start(
                configuration: ServerConfiguration(), directory: folder.appending(path: "server"), registrationToken: "t")
        }

        // Assert
        guard case .processExited(let name, let exit, let tail) = failure else {
            Issue.record("expected processExited, got \(String(describing: failure))")
            return
        }
        #expect(name == "tuwunel")
        #expect(exit == .exited(4))
        #expect(tail.contains("fatal: no database"))
    }

    /// Both exit waits of a process, a cleanup's (`exited()`) and a test step's (`waitForExit()`), are pending waits of
    /// the test that waits, named after the process. Each registers as it begins, also for a process that already
    /// ended; while the process runs, both stay pending until its exit ends them.
    @Test func exitWaitsArePendingWaitsOfTheirTestUntilTheExitEndsThem() async throws {
        // Arrange
        let ended = try Self.echo(named: "echo-ended", output: .lines)
        ended.closeInput()
        let running = try Self.echo(named: "echo-running", output: .lines)
        let own = RunningTest.test(id: String(describing: try #require(Test.current).id))
        let runningExit: @Sendable (PendingWait) -> Bool = { $0.test == own && $0.awaits == "echo-running to exit" }

        // Act
        let cleanupWait = await Self.firstWait { _ = await ended.exited() }
        let stepWait = try await Self.firstWait { _ = try await ended.waitForExit() }
        /* Both register, so the sightings below find the running process's waits instead of parking the test. */
        try #require(cleanupWait?.awaits == "echo-ended to exit")
        try #require(stepWait?.awaits == "echo-ended to exit")
        let cleanup = Task { await running.exited() }
        let step = Task { try await running.waitForExit() }
        let first = await PendingWaits.shared.sighting(where: runningExit)
        let second = await PendingWaits.shared.sighting { runningExit($0) && $0.number != first.number }
        let during = PendingWaits.shared.pending.filter { $0.test == own }
        running.closeInput()
        let exits = try await [cleanup.value, step.value]
        let after = PendingWaits.shared.pending.filter { $0.test == own }

        // Assert
        #expect(during == [first, second])
        #expect(exits == [.exited(0), .exited(0)])
        #expect(after.isEmpty)
    }

    /// A server that has not logged its listening line is a pending wait of the test that starts it, named for that
    /// line. The wait registers as the start begins waiting, also for a server whose lifeline closed as it launched;
    /// while the server stays silent it is pending until cancelling the start ends it, stops the server and fails the
    /// start as cancelled.
    @Test func readinessWaitIsAPendingWaitOfItsTestUntilTheStartEnds() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "silent")
        let pipe = try await NamedPipe.make(named: "never-written", in: folder)
        let standIn = try StandInServer.write(named: "fake-silent", in: folder, script: "exec cat \(pipe.quoted)")
        let launcher = StandInServer.launcher(executable: standIn)
        let own = RunningTest.test(id: String(describing: try #require(Test.current).id))
        let readinessWait = "tuwunel to log its listening address"
        let closingAtLaunch = StartPhaseObserver { phase in
            if case .launched(let process) = phase {
                process.closeInput()
            }
        }

        // Act
        let closedServerWait = await Self.firstWait {
            _ = try? await launcher.start(
                configuration: ServerConfiguration(), directory: folder.appending(path: "closed"), registrationToken: "t",
                phases: closingAtLaunch)
        }
        /* It registers, so the sighting below finds the silent server's wait instead of parking the test. */
        try #require(closedServerWait?.awaits == readinessWait)
        let silent = Task {
            try await launcher.start(
                configuration: ServerConfiguration(), directory: folder.appending(path: "silent"), registrationToken: "t")
        }
        let readiness = await PendingWaits.shared.sighting { $0.test == own && $0.awaits == readinessWait }
        let during = PendingWaits.shared.pending.filter { $0.test == own }
        silent.cancel()
        let failure = await #expect(throws: HarnessFailure.self) { _ = try await silent.value }
        let after = PendingWaits.shared.pending.filter { $0.test == own }

        // Assert
        #expect(during == [readiness])
        #expect(failure == .cancelled(what: readinessWait))
        #expect(after.isEmpty)
    }

    /// The first wait the running test begins on `PendingWaits.shared` while `body` runs, or `nil` when `body` begins
    /// none.
    ///
    /// The sighting is armed before `body` starts: it is the one tracked task of an activity of its own, which is
    /// quiescent only once the sighting has registered its watcher and parked. So a wait that begins and ends inside
    /// `body` is seen as it begins. When `body` began none, a wait of the probe's own ends the sighting, and a missing
    /// registration fails the caller's assertion instead of parking the test.
    private static func firstWait(during body: () async throws -> Void) async rethrows -> PendingWait? {
        let test = RunningTest.current
        let activity = Activity.tracked()
        let sighting = activity.root("pending-wait sighting") { await PendingWaits.shared.sighting { $0.test == test } }
        await activity.quiescent()
        try await body()
        let none = "no wait began"
        await PendingWaits.shared.awaiting(none) {}
        let seen = await sighting.value
        return seen.awaits == none ? nil : seen
    }
}
