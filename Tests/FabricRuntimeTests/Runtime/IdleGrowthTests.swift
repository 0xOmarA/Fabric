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
/// runtime of the agent role owns an account whose homeserver answers every long poll empty at its timeout, and every
/// clock is one manual source, so simulated hours run the agent's own timers (long polls, safety passes, the
/// reconciler's timed passes, the watchdogs) exactly as often as the hours hold them. Growth is read as exact counts:
/// the composition's census (its tracked tasks, live counters and held bytes), the clocks' sleepers and the server's
/// parked requests, never a footprint.
@Suite(.scratchDirectory)
struct IdleGrowthTests {
    /// After the first simulated hour (the launch's one-off work done: acquisition, the first sync, the first passes),
    /// five more hours change nothing in the census, the sleepers or the parked requests, while the long polls went on
    /// (one per 30 s timeout, so the hours were really run).
    @Test func agentRuntimeHasNoTimeDrivenGrowthOverSimulatedHours() async throws {
        // Arrange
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
        _ = server.answer(.sync, with: .ok(try JSONDocument.parse(Array(Self.firstBatch.utf8)).root.decode(JSONValue.self)))
        await time.settle()
        await time.advance(by: .seconds(3_600))
        let census = unit.environment.resources
        let afterOneHour = IdleReading(census: census.snapshot(), sleepers: time.sleeperCount, parked: server.parked.count)
        let pollsAfterOneHour = server.count(matching: .sync)

        // Act
        await time.advance(by: .seconds(5 * 3_600))
        let afterSixHours = IdleReading(census: census.snapshot(), sleepers: time.sleeperCount, parked: server.parked.count)
        let pollsInTheFiveHours = server.count(matching: .sync) - pollsAfterOneHour
        await runtime.quit(.terminating)
        await running.value
        server.shutDown()

        // Assert
        #expect(try afterSixHours.census.difference(from: afterOneHour.census).isEmpty)
        #expect(afterSixHours.sleepers == afterOneHour.sleepers)
        #expect(afterSixHours.parked == afterOneHour.parked)
        #expect(pollsInTheFiveHours >= 5 * 3_600 / 30)
    }

    /// The first `/sync` answer: a position and nothing else, so every later poll has a `since` the server answers empty.
    static let firstBatch = #"{"next_batch":"s1","rooms":{"join":{}}}"#
}

/// What an idle process holds at one moment.
private struct IdleReading {
    /// The composition's census.
    let census: CensusSnapshot
    /// The tasks parked on either clock.
    let sleepers: Int
    /// The requests the server holds unanswered.
    let parked: Int
}
