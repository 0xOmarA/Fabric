import FabricAPI
import FabricCore
import FabricJSON
import FabricRuntime
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// The sync loop's supervision against tuwunel (backbone 6.4; PN 1.10.2; C2, C16): the integration variant of BB-A21,
/// in one process with the runtime's awake clock advanced by the test.
@Suite(.serialized, .scratchDirectory)
struct SupervisionIntegrationTests {
    /// The proxy black-holes every long poll: after twice the deadline of awake time the watchdog restarts the loop
    /// (a new `/sync` arrives), after ten minutes without progress health shows `syncStalled`, and once the fault
    /// clears into a 500, an HTML 429 and a malformed body, sync answers again and health is clear.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(3)))
    func supervisorRestartsStalledSyncAndReportsIt() async throws {
        try await RuntimeScenario.with(time: .virtual) { scenario in
            // Arrange
            let awake = try #require(scenario.awake)
            let device = try await scenario.signIn("stall")
            let runtime = try scenario.processRuntime()
            let running = Task { await runtime.run() }
            let owner = try await scenario.owner(of: device, in: runtime)
            _ = try await scenario.firstSync(of: device)
            let longPolls = try await scenario.proxy.addRule(RuntimeScenario.longPoll, .blackHole)
            try await eventually("a long poll is black-holed", timeout: .seconds(30)) { try await scenario.proxy.pending().blackHoles >= 1 }

            // Act
            awake.advanceAwake(by: .seconds(89))
            let before = owner.watchdog.verdict.restart
            awake.advanceAwake(by: .seconds(2))
            try await eventually("the watchdog restarts the loop") { owner.watchdog.restartGeneration >= 1 }
            try await scenario.proxy.removeRule(longPolls)
            let hole = try await scenario.proxy.addRule(RuntimeScenario.continuation, .blackHole)
            try await eventually("health shows the stall", timeout: .seconds(30), interval: .milliseconds(50)) {
                awake.advanceAwake(by: .seconds(30))
                return await scenario.health(of: device) == .degraded(.syncStalled)
            }
            let stalled = await scenario.health(of: device)
            let mark = try await scenario.proxy.log().count
            try await scenario.proxy.removeRule(hole)
            for fault in SyncFaults.recovery {
                let logged = try await scenario.proxy.log().count
                try await scenario.proxy.addRule(RuntimeScenario.continuation, fault, times: 1)
                try await eventually("the loop meets the fault", timeout: .seconds(60), interval: .milliseconds(50)) {
                    awake.advanceAwake(by: .seconds(5))
                    return try await scenario.proxy.log(since: logged).contains { $0.path == RuntimeScenario.syncPath && !$0.faults.isEmpty && $0.progress == .finished }
                }
            }
            try await eventually("sync answers again and health clears", timeout: .seconds(60), interval: .milliseconds(50)) {
                awake.advanceAwake(by: .seconds(5))
                let answered = try await scenario.proxy.log(since: mark).contains { $0.path == RuntimeScenario.syncPath && $0.status == 200 && $0.faults.isEmpty }
                let health = await scenario.health(of: device)
                return answered && health == .healthy
            }
            let answers = try await scenario.proxy.log(since: mark).filter { $0.path == RuntimeScenario.syncPath && $0.progress == .finished }
            await runtime.quit(.terminating)
            await running.value

            // Assert
            #expect(before == .keepRunning)
            #expect(owner.watchdog.restartGeneration >= 2)
            #expect(stalled == .degraded(.syncStalled))
            #expect(answers.filter { !$0.faults.isEmpty }.compactMap(\.status) == [500, 429, 200])
            #expect(answers.contains { $0.status == 200 && $0.faults.isEmpty })
        }
    }
}

/// The faults BB-A21 clears into.
enum SyncFaults {
    /// A 500, an HTML 429 and a malformed 200 body, in this order.
    static let recovery: [ProxyFault] = [
        .replace(ReplacementResponse(status: 500, body: .json(["errcode": "M_UNKNOWN"])), forward: .never),
        .replace(ReplacementResponse(status: 429, body: .text("<html><body>Too Many Requests</body></html>"), contentType: "text/html"), forward: .never),
        .replace(ReplacementResponse(status: 200, body: .text("{\"next_batch\": "), contentType: "application/json"), forward: .never),
    ]
}
