import FabricAccount
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Testing

/// An idle agent leaks nothing over time (PN 1.15, backbone 6.4; docs/TESTING.md rule 3): the production process
/// runtime of the agent role owns an account over a `MemoryHomeserver`, and every clock is one manual source, so
/// simulated time runs the agent's own timers (long-poll deadlines and their restarts, safety passes, the reconciler's
/// timed passes, the watchdogs) exactly as often as the time holds them. Growth is read as exact counts: the
/// composition's census (its tracked tasks, live counters and held bytes), the clocks' sleepers and the server's parked
/// requests, never a footprint.
@Suite(.scratchDirectory)
struct IdleGrowthTests {
    /// The server holds every long poll open and never answers it (a quiet server or a connection that went silent),
    /// so the agent's sync restarts each poll at its first-byte deadline. After the first simulated hour (the launch's
    /// one-off work done: acquisition, the first sync, the first passes), five more hours change nothing in the census,
    /// the sleepers or the parked requests, while the restarts went on.
    @Test func agentRuntimeHasNoTimeDrivenGrowthOverSimulatedHours() async throws {
        // Arrange
        let launch = try await IdleLaunch.owning()
        launch.server.setLongPolls(.parkUntilAnswered)
        await launch.time.advance(by: .seconds(3_600))
        let afterOneHour = launch.reading()

        // Act
        await launch.time.advance(by: .seconds(5 * 3_600))
        let afterSixHours = launch.reading()
        await launch.quit()

        // Assert
        #expect(try afterSixHours.census.difference(from: afterOneHour.census).isEmpty)
        #expect(afterSixHours.sleepers == afterOneHour.sleepers)
        #expect(afterSixHours.parked == afterOneHour.parked)
        #expect(afterSixHours.polls > afterOneHour.polls)
    }

    /// The server answers every long poll empty at its 30 s timeout, as an idle real server does, and the agent asks
    /// again each time (one committed `/sync` response per poll). After ten minutes, the next twenty minutes (forty
    /// answered polls) change nothing in the census, the sleepers or the parked requests.
    @Test func answeredLongPollsOfAnIdleAgentLeaveNothingBehind() async throws {
        // Arrange
        let launch = try await IdleLaunch.owning()
        await launch.time.advance(by: .seconds(600))
        let afterTenMinutes = launch.reading()

        // Act
        await launch.time.advance(by: .seconds(1_200))
        let afterHalfAnHour = launch.reading()
        await launch.quit()

        // Assert
        #expect(try afterHalfAnHour.census.difference(from: afterTenMinutes.census).isEmpty)
        #expect(afterHalfAnHour.sleepers == afterTenMinutes.sleepers)
        #expect(afterHalfAnHour.parked == afterTenMinutes.parked)
        #expect(afterHalfAnHour.polls - afterTenMinutes.polls == 1_200 / 30)
    }
}

/// The agent's production process runtime owning a signed-in, initialised account over a `MemoryHomeserver` on the
/// same manual source, its first `/sync` answered with a position, so every later poll has a `since`.
private struct IdleLaunch {
    /// The clocks of the process and the server.
    let time: ManualTimeSource
    /// The homeserver.
    let server: MemoryHomeserver
    /// The unit whose environment the process runs over.
    let unit: RuntimeUnit
    /// The process runtime.
    let runtime: ProcessRuntime
    /// The process's run.
    let running: Task<Void, Never>

    /// The first `/sync` answer: a position and nothing else.
    static let firstBatch = #"{"next_batch":"s1","rooms":{"join":{}}}"#

    /// Starts the agent, waits until it owns the account and its first `/sync` arrived, answers it and settles.
    static func owning() async throws -> IdleLaunch {
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource, sender: server.sender(time: time.timeSource))
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.agent") { await runtime.run() }
        await recorder.waitForOwning()
        _ = await server.awaitRequest(.sync)
        _ = server.answer(.sync, with: .ok(try JSONDocument.parse(Array(firstBatch.utf8)).root.decode(JSONValue.self)))
        await time.settle()
        return IdleLaunch(time: time, server: server, unit: unit, runtime: runtime, running: running)
    }

    /// What the process holds now.
    func reading() -> IdleReading {
        IdleReading(
            census: unit.environment.resources.snapshot(), sleepers: time.sleeperCount, parked: server.parked.count,
            polls: server.count(matching: .sync))
    }

    /// Quits the process and stops the server, so nothing stays parked.
    func quit() async {
        await runtime.quit(.terminating)
        await running.value
        server.shutDown()
    }
}

/// What an idle process holds at one moment.
private struct IdleReading {
    /// The composition's census.
    let census: CensusSnapshot
    /// The tasks parked on either clock.
    let sleepers: Int
    /// The requests the server holds unanswered.
    let parked: Int
    /// The `/sync` requests the server received so far.
    let polls: Int
}
