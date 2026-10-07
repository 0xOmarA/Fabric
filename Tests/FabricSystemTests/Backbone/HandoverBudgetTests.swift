import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Handover budgets between two `FabricHost` processes (backbone 3.3, 9.1; C11, C52; attacks R3-PERFORMANCE-01,
/// R3-PERFORMANCE-10): the agent's yield to a launching app and a killed owner's replacement. They assert wall-clock
/// budgets, so this is a Budget suite: `scripts/test.sh bench` runs it alone from a release build.
@Suite(.serialized, .scratchDirectory)
struct HandoverBudgetTests {
    /// BB-A2's budget: when the owning app is killed, the agent, standing by on `app.lock`, acquires within a second of
    /// the kill with the next generation (the kernel releases both locks at the app's death).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func killedOwnerIsReplacedWithinOneSecond() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signIn("killed", through: agent)
            let first = try await agent.waitForOwning(account.key)
            let app = try await scenario.launch(.app)
            let second = try await app.waitForOwning(account.key)
            try await agent.waitForState("observing", of: account.key, skipping: 2)

            // Act
            try await app.kill()
            let killed = ContinuousClock.now
            let third = try await agent.waitForOwning(account.key, after: first, timeout: .seconds(30))
            let takeover = ContinuousClock.now - killed

            // Assert
            #expect(second == first + 1)
            #expect(third == second + 1)
            #expect(takeover < .seconds(1))
        }
    }

    /// BB-A33. (a) While the agent's long poll is black-holed, and in a second run while its first request (`timeout=0`)
    /// waits 90 s for its first byte, an app launch makes the agent cancel the request at once: the app owns within
    /// 300 ms of its start. (b) While a 5 MB response throttled to 1 MB/s flows to the agent, the agent finishes and
    /// applies it, and the app owns within 300 ms of the response's completion; the 5 MB are delivered once, so the
    /// server was asked for that `since` once (the app's first request starts from the position the agent committed).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)))
    func yieldCancelsRequestWithoutBytesAndFinishesFlowingResponse() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let longPolls = try await scenario.proxy.addRule(SystemSync.longPoll, .blackHole)
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signIn("yield", through: agent)
            try await agent.waitForOwning(account.key)
            try await eventually("a long poll is black-holed", timeout: .seconds(30)) { try await scenario.proxy.pending().blackHoles >= 1 }
            let creator = try await scenario.instance.registerUser(prefix: "creator")
            let heavy = try await scenario.heavyRoom(by: creator, inviting: account, count: 90, size: 58_000)

            // Act
            let blackHoled = try await scenario.launch(.app)
            try await blackHoled.waitForOwning(account.key)
            let byteLessWait = try blackHoled.acquisitionTime(of: account.key)
            try await scenario.proxy.removeRule(longPolls)
            try await blackHoled.quit()
            try await agent.quit()
            let delayedMark = try await scenario.logMark()
            try await scenario.proxy.addRule(SystemSync.continuation, .delay(.seconds(90), at: .firstByte), times: 1)
            let delayedAgent = try await scenario.launch(.agent)
            try await eventually("the agent's first request waits for its first byte", timeout: .seconds(30)) {
                try await scenario.syncLog(since: delayedMark).contains { $0.faults.contains("delay") && $0.progress == .inFlight }
            }
            let delayed = try await scenario.launch(.app)
            try await delayed.waitForOwning(account.key)
            let firstByteWait = try delayed.acquisitionTime(of: account.key)
            try await delayed.quit()
            try await delayedAgent.quit()
            try await scenario.join(heavy, as: account)
            let flowingMark = try await scenario.logMark()
            try await scenario.proxy.addRule(SystemSync.continuation, .throttle(bytesPerSecond: 1_000_000), times: 1)
            _ = try await scenario.launch(.agent)
            let flowing = try await eventuallyFinds("the throttled response flows", timeout: .seconds(30)) {
                try await scenario.syncLog(since: flowingMark).first { $0.faults.contains("throttle") && $0.bytesOut > 0 && $0.progress == .inFlight }?.index
            }
            let finishing = try await scenario.launch(.app)
            let handover = try await HandoverTiming.measure(response: flowing, scenario: scenario, app: finishing, account: account.key)
            try await finishing.waitForOwning(account.key)
            try await eventually("the app has synced after the handover", timeout: .seconds(60)) {
                try await scenario.syncLog(since: flowingMark).contains { $0.index > flowing && $0.status == 200 && $0.progress == .finished }
            }
            let large = try await scenario.syncLog(since: flowingMark).filter { $0.bytesOut >= 4_000_000 }

            // Assert
            #expect(byteLessWait < .milliseconds(300))
            #expect(firstByteWait < .milliseconds(300))
            #expect(handover.afterCompletion < .milliseconds(300))
            #expect(large.count == 1)
            #expect(large.first?.status == 200)
        }
    }
}

/// When a handover waited for a flowing response: the response's completion and the app's owning, both seen by the
/// test polling the proxy's log and the app's events every 10 ms. The proxy marks a response finished only after its
/// handler wrote the last byte, so an owning seen a few milliseconds before that reads as a small negative time; that
/// the agent finished the response rather than the app asking for it again is what the count of 5 MB answers shows.
private struct HandoverTiming {
    /// The time from the completion to the owning.
    let afterCompletion: Duration

    /// Measures the handover after log entry `response`.
    static func measure(response: Int, scenario: SystemScenario, app: SystemHost, account: AccountKey) async throws -> HandoverTiming {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(120)
        var completed: ContinuousClock.Instant?
        var owned: ContinuousClock.Instant?
        while clock.now < deadline, completed == nil || owned == nil {
            if owned == nil, app.ownership(of: account).contains(where: { $0.state == "owning" }) {
                owned = clock.now
            }
            if completed == nil, try await scenario.proxy.log(since: response).first(where: { $0.index == response })?.progress == .finished {
                completed = clock.now
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard let completed, let owned else {
            throw HarnessFailure.timedOut(what: "the flowing response to complete and the app to own")
        }
        return HandoverTiming(afterCompletion: completed.duration(to: owned))
    }
}
