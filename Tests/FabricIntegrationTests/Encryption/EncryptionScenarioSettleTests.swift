import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The encryption scenario's settle waits for a change instead of asking again in a loop (docs/TESTING.md 2,
/// Processes): while the proxy and the coordinator disagree and neither moves, it sits on the next change of either
/// side, so a request in transit costs a round, not a core. Before, it read both again as fast as the proxy answered,
/// 1,655 rounds in 19 s in one settle of the week test, which past the stall watch on a loaded Mac.
@Suite(.scratchDirectory)
struct EncryptionScenarioSettleTests {
    /// A request Fabric never sent is held at the proxy, so the proxy has one open request the coordinator does not
    /// know of, and nothing moves on either side. While the settle waits, the test registers a user straight on the
    /// server (real time passes, the proxy sees nothing); then it releases the request, and the settle returns. It took
    /// no more than a handful of rounds however long the wait lasted. Level L1 (tuwunel, proxy).
    @Test
    func settleWaitsForAChangeWhileTheProxyAndTheCoordinatorDisagree() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            _ = try await scenario.proxy.addRule(
                ProxyMatch(method: .get, path: "^/_matrix/client/versions$"), .hold(name: "stranger", until: .release))
            let url = scenario.proxy.url.appending(path: "_matrix/client/versions")
            let stranger = Task { try await URLSession.shared.data(from: url) }
            _ = try await scenario.proxy.awaitPending(.holdsNamed("stranger"), .atLeast(1))
            let before = scenario.settleRounds.total

            // Act
            async let settled: Void = scenario.settle()
            _ = try await scenario.register("bystander")
            _ = try await scenario.register("passerby")
            _ = try await scenario.proxy.release(name: "stranger")
            try await settled
            let rounds = scenario.settleRounds.total - before
            let answer = try await stranger.value

            // Assert
            #expect(rounds <= 4)
            #expect((answer.1 as? HTTPURLResponse)?.statusCode == 200)
        }
    }
}
