import FabricJSON
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricTestHarness

/// Tests of how a JSON-lines peer is waited on (ES 1.13.2): answers resume their command by id, events their waiter by
/// name, the end of the peer fails what still waits with its exit and log, and cancellation ends a wait. The
/// counterpart is `Tests/Peers/harness/scripted_peer.py`, which prints only the lines a command tells it to, so no
/// outcome depends on timing.
@Suite(.scratchDirectory) struct JSONLinePeerTests {
    /// Starts the scripted peer with its log in a fresh scratch folder.
    private static func scriptedPeer() throws -> JSONLinePeer {
        let environment = HarnessEnvironment.current
        let folder = try TestScratch.newFolder(named: "scripted-peer")
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "scripted-peer", executable: environment.python,
                arguments: ["-u", environment.peersDirectory.appending(path: "harness/scripted_peer.py").path(percentEncoded: false)],
                environment: ["PYTHONDONTWRITEBYTECODE": "1"], logFile: folder.appending(path: "scripted-peer.log"),
                input: .commands, output: .lines))
        return JSONLinePeer(process: process)
    }

    /// An event line and an answer to another id printed before a command's own answer neither answer it nor get lost:
    /// the command gets its own result, the events are kept in order, and the next command gets the next answer.
    @Test func answerIsMatchedByItsIdAmongEventsAndForeignAnswers() async throws {
        // Arrange
        let peer = try Self.scriptedPeer()
        let lines: JSONValue = [
            #"{"event": "tick", "data": {"n": 1}}"#, #"{"id": 99, "ok": true, "result": {"foreign": true}}"#,
            #"{"event": "tick", "data": {"n": 2}}"#,
        ]

        // Act
        let emitted = try await peer.send("emit", ["lines": lines])
        let echoed = try await peer.send("echo", ["value": 7])
        await peer.stop()

        // Assert
        #expect(try emitted.decode(Int.self, at: "emitted") == 3)
        #expect(try echoed.decode(Int.self, at: "value") == 7)
        #expect(try peer.events(named: "tick").map { try $0.data.decode(Int.self, at: "n") } == [1, 2])
    }

    /// An event wait takes the first event of its name that its predicate accepts, skipping earlier ones of the name.
    @Test func eventWaitTakesTheFirstEventItsPredicateAccepts() async throws {
        // Arrange
        let peer = try Self.scriptedPeer()
        let wait = Task { try await peer.waitForEvent(named: "tick") { (try? $0.decode(Int.self, at: "n")) == 2 } }

        // Act
        _ = try await peer.send(
            "emit",
            ["lines": [#"{"event": "tock", "data": {"n": 2}}"#, #"{"event": "tick", "data": {"n": 1}}"#, #"{"event": "tick", "data": {"n": 2}}"#]])
        let event = try await wait.value
        await peer.stop()

        // Assert
        #expect(event.name == "tick")
        #expect(try event.data.decode(Int.self, at: "n") == 2)
    }

    /// A peer that exits while a command waits fails the command with its exit status and the tail of its log, and a
    /// wait for an event that never came fails the same way.
    @Test func peerExitFailsTheWaitingCommandAndEventWaitWithItsExitAndLog() async throws {
        // Arrange
        let peer = try Self.scriptedPeer()
        let eventWait = Task { try await peer.waitForEvent(named: "never") }

        // Act
        let commandFailure = await #expect(throws: HarnessFailure.self) {
            _ = try await peer.send("exit", ["status": 3, "stderr": "going away"])
        }
        let eventFailure = await #expect(throws: HarnessFailure.self) { _ = try await eventWait.value }

        // Assert
        guard case .processExited(let name, let exit, let tail) = commandFailure else {
            Issue.record("expected processExited, got \(String(describing: commandFailure))")
            return
        }
        #expect(name == "scripted-peer")
        #expect(exit == .exited(3))
        #expect(tail.contains("going away"))
        #expect(eventFailure == .processExited(name: "scripted-peer", exit: .exited(3), logTail: tail))
    }

    /// Stopping a peer a test froze with `SIGSTOP` lets it run again, so it reads the end of its input and exits on its
    /// own instead of staying frozen with the stop waiting for it.
    @Test func stoppingAFrozenPeerLetsItReadTheEndOfItsInputAndExit() async throws {
        // Arrange
        let peer = try Self.scriptedPeer()
        _ = try await peer.send("echo", ["ready": true])
        try await ProcessController(process: peer.process).stop()

        // Act
        await peer.stop()

        // Assert
        #expect(peer.process.exit == .exited(0))
    }

    /// Peers stopped together all end even when the first one's shutdown waits for a later one's: the first stands by
    /// at the end of its input for a lock the second holds until it exits (an agent host behind the app host's
    /// `app.lock`), so every input must be closed before any exit is awaited.
    @Test func peersStoppedTogetherEndWhenTheFirstWaitsForALaterOnesExit() async throws {
        // Arrange
        let standingBy = try Self.scriptedPeer()
        let holder = try Self.scriptedPeer()
        let lock = try TestScratch.newFolder(named: "peer-lock").appending(path: "app.lock", directoryHint: .notDirectory)
        _ = try await holder.send("hold_lock", ["path": .string(lock.path(percentEncoded: false))])
        _ = try await standingBy.send("lock_at_end", ["path": .string(lock.path(percentEncoded: false))])

        // Act
        await JSONLinePeer.stop(together: [standingBy, holder])

        // Assert
        #expect(standingBy.process.exit == .exited(0))
        #expect(holder.process.exit == .exited(0))
    }

    /// A command the peer never answers is a pending wait of the test that sent it, naming the peer, the command and
    /// its id, so the runner's watchdog can report it; cancelling the command ends the wait.
    @Test func unansweredCommandIsAPendingWaitOfItsTestUntilItIsCancelled() async throws {
        // Arrange
        let peer = try Self.scriptedPeer()
        let own = RunningTest.test(id: String(describing: try #require(Test.current).id))
        let silent = Task { try await peer.send("silent") }

        // Act
        let pending = await PendingWaits.shared.sighting { $0.test == own && $0.awaits.hasPrefix("scripted-peer to answer") }
        silent.cancel()
        await #expect(throws: HarnessFailure.self) { _ = try await silent.value }
        let left = PendingWaits.shared.pending.filter { $0.test == own }
        await peer.stop()

        // Assert
        #expect(pending.awaits == "scripted-peer to answer silent (command 1)")
        #expect(left.isEmpty)
    }

    /// Cancelling the task of a command the peer never answers ends the wait as cancelled, and the peer still serves
    /// the next command.
    @Test func cancelledCommandWaitEndsCancelledAndThePeerKeepsServing() async throws {
        // Arrange
        let peer = try Self.scriptedPeer()
        let silent = Task { try await peer.send("silent") }

        // Act
        silent.cancel()
        let failure = await #expect(throws: HarnessFailure.self) { _ = try await silent.value }
        let echoed = try await peer.send("echo", ["after": true])
        await peer.stop()

        // Assert
        #expect(failure == .cancelled(what: "scripted-peer to answer silent"))
        #expect(try echoed.decode(Bool.self, at: "after"))
    }

    /// A command to a peer that is ending fails with the peer's own exit however the end and the command interleave:
    /// killed just before the command (the write may still fit the pipe, fail on the closed pipe, or find the exit
    /// recorded), killed and reaped before it, or with its input closed, where the write is refused before the peer has
    /// even read the end of its input. A failed write never surfaces as a transport failure of its own.
    @Test(arguments: EndingPeer.allCases)
    func commandToAPeerThatIsEndingFailsWithItsExit(_ ending: EndingPeer) async throws {
        // Arrange
        let peer = try Self.scriptedPeer()
        _ = try await peer.send("echo", ["ready": true])
        await ending.end(peer.process)

        // Act
        let failure = await #expect(throws: HarnessFailure.self) { _ = try await peer.send("echo", ["late": true]) }

        // Assert
        guard case .processExited(let name, let exit, _) = failure else {
            Issue.record("expected the peer's exit, got \(String(describing: failure))")
            return
        }
        #expect(name == "scripted-peer")
        #expect(exit == ending.expectedExit)
    }
}

/// How a peer ends before its next command, for `commandToAPeerThatIsEndingFailsWithItsExit`.
enum EndingPeer: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// `SIGKILL` sent right before the command, its exit not awaited.
    case killedJustBefore
    /// `SIGKILL` sent and the exit awaited before the command.
    case killedAndReaped
    /// The peer's input closed before the command; it exits at the end of its input.
    case inputClosed

    /// The test case's name.
    var testDescription: String { rawValue }

    /// Ends `process` this way.
    func end(_ process: ManagedProcess) async {
        switch self {
        case .killedJustBefore:
            process.send(.kill)
        case .killedAndReaped:
            process.send(.kill)
            _ = await process.exited()
        case .inputClosed:
            process.closeInput()
        }
    }

    /// The exit the command's failure carries.
    var expectedExit: ProcessExit {
        switch self {
        case .killedJustBefore, .killedAndReaped: .signaled(SIGKILL)
        case .inputClosed: .exited(0)
        }
    }
}
