import FabricCore
import FabricJSON
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// A slow but flowing response is never cut by Fabric (backbone 6.4, 3.3; PN 1.10.2; C2, C82; attacks R1-P1, R1-P2):
/// the agent role with its watchdog, ledger and poster waits for a skeleton whose first byte comes after 90 s and whose
/// body then arrives at 20 KB/s.
@Suite(.serialized, .scratchDirectory)
struct FlowingResponseSystemTests {
    /// BB-A24 (full variant, moved here from W6.1 because it needs the agent role, the watchdog, the ledger and the
    /// poster): a new device of a user in a room with about 5 MB of skeleton state (`m.space.child` events, a type the
    /// skeleton filter lists) signs in through an agent host; the proxy holds the skeleton's first byte for 90 s and then
    /// throttles its body to 20 KB/s. Every request carrying the skeleton filter is marked at the proxy (a zero delay
    /// that never runs out), so a skeleton Fabric cut and asked for again shows as a second marked request, and the
    /// proxy counts only the body bytes it handed to the connection, so a cut one shows short of the body. The agent asks
    /// for the skeleton once and receives all of it, the store reaches `initialized`, and health shows progress (catching
    /// up) and never a stall.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(12)))
    func flowingResponseIsNeverCutByFabric() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let creator = try await scenario.instance.registerUser(prefix: "creator")
            let user = try await scenario.instance.registerUser(prefix: "flowing")
            let heavy = try await scenario.createRoom(named: "heavy", by: creator, inviting: user)
            try await scenario.join(heavy, user: user)
            try await scenario.fillState(of: heavy, by: creator, count: 90, size: 58_000, type: "m.space.child")
            let skeleton = ProxyMatch(path: SystemSync.any.path, since: .absent, query: ["filter": SyncFilter.skeleton(.initialLogin).text])
            try await scenario.proxy.addRule(skeleton, .delay(.seconds(90), at: .firstByte), times: 1)
            try await scenario.proxy.addRule(skeleton, .throttle(bytesPerSecond: 20_000), times: 1)
            try await scenario.proxy.addRule(skeleton, .delay(.zero, at: .request))
            let agent = try await scenario.launch(.agent)

            // Act
            let account = try await agent.provision(user, homeserver: scenario.homeserver)
            try await agent.waitForOwning(account.key)
            let lifecycle = try await eventuallyFinds("the store is initialized", timeout: .seconds(600), interval: .seconds(1)) {
                let value = try? await agent.probe("position", account: account.key).decode(String.self, at: "lifecycle")
                return value == "initialized" ? value : nil
            }
            let skeletons = try await scenario.proxy.log().filter { $0.path == SystemSync.path && $0.faults.contains("delay") }
            let health = agent.channel.events(named: "health").compactMap { try? $0.data.decode(String.self, at: "health") }

            // Assert
            #expect(lifecycle == "initialized")
            #expect(skeletons.count == 1)
            #expect(skeletons.first?.faults.contains("throttle") == true)
            #expect(skeletons.first?.status == 200)
            #expect(skeletons.first?.progress == .finished)
            #expect((skeletons.first?.bytesOut ?? 0) > 90 * 58_000)
            #expect(health.contains { $0.hasPrefix("catchingUp") })
            #expect(!health.contains { $0.contains("syncStalled") })
        }
    }
}
