import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The budgets of a large catch-up applied by the agent role (backbone 9.1; DC 6.3, 6.4, 6.5; C20, C76; attacks R1-P3):
/// every transaction under 200 ms, the agent's footprint under 40 MB, an app launch while the agent still owns after the
/// catch-up owning within the handover budget, and an app launch during the 40,000-member join owning within the
/// conditional handover budget. They are wall-clock and footprint budgets of a release build, so this is a Budget
/// suite: `scripts/test.sh bench` runs it alone from a release build. The kills of BB-A22 need the debug crash points
/// and are `LargeCatchUpSystemTests`.
@Suite(.serialized, .scratchDirectory)
struct LargeCatchUpBudgetTests {
    /// BB-A22's transaction, footprint and handover budgets: one agent applies `LargeCatchUp`'s catch-up (1,500 rooms
    /// of 20 messages, 3,000 room keys, a join inflated to 40,000 members, a muting push rule), every continuation
    /// delivered with `rooms` ahead of `to_device` and `account_data`, through the final segment that advances its
    /// position (the join and the keys can arrive before most rooms). Every `store.transaction` signpost of the agent
    /// is under 200 ms (the signpost is Fabric's own measurement around `BEGIN` to `COMMIT`: a weaker oracle), and the
    /// agent's footprint stays under 40 MB: the kernel's high-water mark of its physical footprint (its lifetime maximum
    /// `phys_footprint`, which the agent reads in-process and answers on its `footprint` line) from its start through the
    /// final segment, so a peak shorter than any sampling interval
    /// is not missed (the shared notification center of the test double is read by the agent's presenter, a cost the
    /// production presenter does not have, so the bound is checked on the whole process as the budget states it). The
    /// host runs in the agent's allocator mode, with the launch-agent plist's environment (`AgentLaunchEnvironment`). The
    /// catch-up's messages waited less than 120 s, so most are live and the agent's poster works through a backlog of
    /// tens of thousands of notifications meanwhile (PN 1.3.4, 1.8.3). Then an app host launches while the agent still
    /// owns, with that backlog and the deferred jobs and intents of the catch-up in hand: no response is receiving
    /// bytes, so the app owns within 300 ms of its start (backbone 9.1, PN 1.3.3; the agent's drain stops at the
    /// chunk in hand, DC 5.5). The app runs the bootstrap, whose chunks the proxy inflates so five encrypted rooms
    /// hold 5,000 members each: the members are applied in state parts, so every transaction of the app stays under
    /// 200 ms too. Backbone 9.1 states the handover budget as a p95, so that launch is the first of 20 samples: 19
    /// more times the app quits, the agent owns again and waits in a long poll that has received no byte, and an app
    /// launches; the 95th percentile of the 20 launch-to-`owning` times is under 300 ms.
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
            try await agent.waitForOwning(catchUp.account.key)
            try await catchUp.waitUntilApplied(by: agent, scenario: scenario)
            try await eventually("the catch-up's final segment advanced the position", timeout: .seconds(1_800), interval: .seconds(1)) {
                (try? await agent.syncToken(of: catchUp.account.key)).map { $0 != catchUp.before } ?? false
            }
            let peak = try await FootprintPeak.of(agent)
            try await CatchUpRooms.inflateBootstrap(catchUp.bootstrapRooms, members: 5_000, scenario: scenario)
            let app = try await scenario.launch(.app)
            let appGeneration = try await app.waitForOwning(catchUp.account.key)
            let handover = try app.acquisitionTime(of: catchUp.account.key)
            _ = try await CatchUpRooms.waitUntilBootstrapped(catchUp.bootstrapRooms, members: 5_000, account: catchUp.account, through: app)
            let transactions = signposts.intervals(named: "store.transaction", of: agent.pid)
            let appTransactions = signposts.intervals(named: "store.transaction", of: app.pid)
            await signposts.stop()
            let later = try await HandoverSamples.collect(
                19, after: HandoverOwner(app: app, generation: appGeneration), agent: agent, account: catchUp.account.key, scenario: scenario)
            let handoverP95 = HandoverSamples.p95(handover, later)

            // Assert
            #expect(!transactions.isEmpty)
            #expect(transactions.allSatisfy { $0 < .milliseconds(200) }, "slowest transaction: \(transactions.max() ?? .zero)")
            #expect(peak > 0)
            #expect(peak < 40 * 1_024 * 1_024, "peak footprint: \(peak) bytes")
            #expect(handoverP95 < .milliseconds(300), "app launch to owning: first \(handover), later \(later)")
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

/// The app host that owns the account between two handover samples, and the generation it owns.
struct HandoverOwner {
    /// The app host.
    let app: SystemHost
    /// Its generation.
    let generation: Int64
}

/// Repeated launch-to-`owning` samples of backbone 9.1's handover budget, which is a p95 (BB-A22).
enum HandoverSamples {
    /// `count` more handovers after `owner`'s: each time the owning app quits, `agent` owns the account again and
    /// waits in a long poll that has received no byte (an entry of the proxy log after its owning, so the quit app's
    /// abandoned poll is never taken for it), and a new app host launches; returns each app's acquisition time.
    static func collect(_ count: Int, after owner: HandoverOwner, agent: SystemHost, account: AccountKey, scenario: SystemScenario) async throws
        -> [Duration]
    {
        var current = owner
        var samples: [Duration] = []
        for _ in 0..<count {
            try await current.app.quit()
            let agentGeneration = try await agent.waitForOwning(account, after: current.generation, timeout: .seconds(120))
            let mark = try await scenario.logMark()
            try await eventually("the agent's long poll waits for its first byte", timeout: .seconds(120), interval: .milliseconds(50)) {
                try await scenario.syncLog(since: mark).contains { $0.query["timeout"] == "30000" && $0.progress == .inFlight && $0.bytesOut == 0 }
            }
            let app = try await scenario.launch(.app)
            let generation = try await app.waitForOwning(account, after: agentGeneration)
            samples.append(try app.acquisitionTime(of: account))
            current = HandoverOwner(app: app, generation: generation)
        }
        return samples
    }

    /// The 95th percentile of `first` and `rest` (nearest rank: the smallest sample at or above 95 % of them; of 20,
    /// the 19th).
    static func p95(_ first: Duration, _ rest: [Duration]) -> Duration {
        let sorted = ([first] + rest).sorted()
        let rank = (sorted.count * 95 + 99) / 100
        return sorted[rank - 1]
    }
}
