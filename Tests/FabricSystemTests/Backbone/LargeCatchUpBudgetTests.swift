import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The budgets of a large catch-up applied by the agent role (backbone 9.1; DC 6.3, 6.4, 6.5; C20, C76; attacks R1-P3):
/// every transaction under 200 ms, the agent's footprint under 40 MB, and an app launch during the 40,000-member join
/// owning within the conditional handover budget. They are wall-clock and footprint budgets of a release build, so this
/// is a Budget suite: `scripts/test.sh bench` runs it alone from a release build. The kills of BB-A22 need the debug
/// crash points and are `LargeCatchUpSystemTests`.
@Suite(.serialized, .scratchDirectory)
struct LargeCatchUpBudgetTests {
    /// BB-A22's transaction and footprint budgets: one agent applies `LargeCatchUp`'s catch-up (1,500 rooms of 20
    /// messages, 3,000 room keys, a join inflated to 40,000 members, a muting push rule), every continuation delivered
    /// with `rooms` ahead of `to_device` and `account_data`. Every `store.transaction` signpost of the agent is under
    /// 200 ms (the signpost is Fabric's own measurement around `BEGIN` to `COMMIT`: a weaker oracle) and its physical
    /// footprint, sampled every half second, stays under 40 MB (the shared notification center of the test double is
    /// read by the agent's presenter, a cost the production presenter does not have, so the bound is checked on the
    /// whole process as the budget states it). Then the agent is killed and an app host runs the bootstrap, whose chunks the proxy inflates so
    /// five encrypted rooms hold 5,000 members each: the members are applied in state parts, so every transaction of the
    /// app stays under 200 ms too.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(120)))
    func largeCatchUpStaysWithinItsTransactionAndFootprintBudgets() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let catchUp = try await LargeCatchUp.prepare(scenario)
            let signposts = try await SignpostCapture.start(folder: scenario.folder)
            try await CatchUpRooms.roomsFirst(scenario: scenario)
            try await CatchUpRooms.inflateJoin(catchUp.joinRoom, members: 40_000, scenario: scenario)

            // Act
            let agent = try await scenario.launch(.agent)
            let sampler = FootprintSampler()
            let sampling = RunFlag()
            let footprint = Task { try await sampler.sample(agent.pid, every: .milliseconds(500), while: sampling) }
            try await agent.waitForOwning(catchUp.account.key)
            try await catchUp.waitUntilApplied(by: agent, scenario: scenario)
            await sampling.stop()
            try await footprint.value
            try await CatchUpRooms.inflateBootstrap(catchUp.bootstrapRooms, members: 5_000, scenario: scenario)
            try await agent.kill()
            let app = try await scenario.launch(.app)
            try await app.waitForOwning(catchUp.account.key)
            _ = try await CatchUpRooms.waitUntilBootstrapped(catchUp.bootstrapRooms, members: 5_000, account: catchUp.account, through: app)
            let transactions = signposts.intervals(named: "store.transaction", of: agent.pid)
            let appTransactions = signposts.intervals(named: "store.transaction", of: app.pid)
            await signposts.stop()
            let peak = await sampler.peak

            // Assert
            #expect(!transactions.isEmpty)
            #expect(transactions.allSatisfy { $0 < .milliseconds(200) }, "slowest transaction: \(transactions.max() ?? .zero)")
            #expect(peak > 0)
            #expect(peak < 40 * 1_024 * 1_024, "peak footprint: \(peak) bytes")
            #expect(!appTransactions.isEmpty)
            #expect(appTransactions.allSatisfy { $0 < .milliseconds(200) }, "slowest app transaction: \(appTransactions.max() ?? .zero)")
        }
    }

    /// BB-A22's app launch during the 40,000-member join (backbone 3.3, 9.1; attacks R3-PERFORMANCE-01,
    /// R3-PERFORMANCE-10): the agent owns, and a second device of the user joins a room while it is down, so the agent's
    /// first continuation carries the join, which the proxy inflates to 40,000 members. (a) That response's first byte
    /// is held for 90 s: an app launch makes the agent cancel it, the app owns within 300 ms of its start and asks for
    /// the join itself (its own continuation, inflated again, gives it the 40,000 members). (b) In a second join the
    /// response flows at 1 MB/s: the agent finishes and applies it, the app owns within 300 ms of its completion (the
    /// download and every segment, the 80 state parts included: backbone 9.1 and PN 1.3.3 count the budget from there,
    /// because the yielding agent applies the response through its final position before it releases), and the
    /// inflated response was delivered in full once. The inflation stays armed for a second continuation, so an app
    /// that asked for that `since` again would receive the join inflated a second time; it receives only what followed.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(20)))
    func appLaunchDuringTheFortyThousandMemberJoinOwnsWithinTheConditionalBudget() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let creator = try await scenario.instance.registerUser(prefix: "creator")
            let user = try await scenario.instance.registerUser(prefix: "joiner")
            let first = try await scenario.launch(.agent)
            let account = try await first.provision(user, homeserver: scenario.homeserver)
            try await first.waitForOwning(account.key)
            try await eventually("the skeleton is applied", timeout: .seconds(120), interval: .milliseconds(200)) {
                (try? await first.syncToken(of: account.key)) != nil
            }
            let unanswered = try await scenario.createRoom(named: "join before its first byte", by: creator, inviting: user)
            let flowing = try await scenario.createRoom(named: "join while it flows", by: creator, inviting: user)
            try await CatchUpRooms.send(25, to: [unanswered, flowing], scenario: scenario, creator: creator)
            try await first.quit()
            let second = try await scenario.logIn(again: user)
            try await scenario.join(unanswered, user: second)
            let byteLessMark = try await scenario.logMark()
            try await CatchUpRooms.inflateJoin(unanswered, members: 40_000, scenario: scenario, times: 2)
            try await scenario.proxy.addRule(SystemSync.continuation, .delay(.seconds(90), at: .firstByte), times: 1)

            // Act
            let waiting = try await scenario.launch(.agent)
            try await eventually("the agent's join response waits for its first byte", timeout: .seconds(60)) {
                try await scenario.syncLog(since: byteLessMark).contains { $0.faults.contains("delay") && $0.progress == .inFlight }
            }
            let byteLess = try await scenario.launch(.app)
            try await byteLess.waitForOwning(account.key)
            let byteLessWait = try byteLess.acquisitionTime(of: account.key)
            let joinedByApp = try await CatchUpRooms.waitForJoined(unanswered, members: 40_000, account: account, through: byteLess)
            try await byteLess.quit()
            try await waiting.quit()
            try await scenario.join(flowing, user: second)
            let flowingMark = try await scenario.logMark()
            try await CatchUpRooms.inflateJoin(flowing, members: 40_000, scenario: scenario, times: 2)
            try await scenario.proxy.addRule(SystemSync.continuation, .throttle(bytesPerSecond: 1_000_000), times: 1)
            let applying = try await scenario.launch(.agent)
            let response = try await eventuallyFinds("the join response flows", timeout: .seconds(60)) {
                try await scenario.syncLog(since: flowingMark).first { $0.faults.contains("throttle") && $0.bytesOut > 0 && $0.progress == .inFlight }?.index
            }
            let finishing = try await scenario.launch(.app)
            let handover = try await HandoverTiming.measure(response: response, from: applying, scenario: scenario, app: finishing, account: account.key)
            try await finishing.waitForOwning(account.key)
            try await eventually("the app has synced after the handover", timeout: .seconds(120)) {
                try await scenario.syncLog(since: flowingMark).contains { $0.index > response && $0.status == 200 && $0.progress == .finished }
            }
            let inflated = try await scenario.syncLog(since: flowingMark).filter { $0.bytesOut >= 4_000_000 }

            // Assert
            #expect(byteLessWait < .milliseconds(300))
            #expect(joinedByApp >= 40_000)
            #expect(handover.afterCompletion < .milliseconds(300))
            #expect(inflated.count == 1)
            #expect(inflated.first?.status == 200)
        }
    }
}

extension CatchUpRooms {
    /// Waits until `room` holds `members` joined members in the store `host` reads; returns the count.
    static func waitForJoined(_ room: RoomId, members: Int64, account: SystemAccount, through host: SystemHost) async throws -> Int64 {
        try await eventuallyFinds("\(room.rawValue) holds \(members) members", timeout: .seconds(600), interval: .seconds(1)) {
            let joined = (try? await host.probe("room", account: account.key, room: room).decode(Int64.self, at: "joined")) ?? 0
            return joined >= members ? joined : nil
        }
    }
}
