import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The room summary follows the server's `/versions` against tuwunel, which serves both paths (DESIGN 3.15's gate,
/// MSC3266): the fault proxy rewrites what the server advertises, and the reader asks the path that answer allows.
@Suite(.scratchDirectory)
struct SummaryGateIntegrationTests {
    /// Advertising v1.14 plus `im.nheko.summary`, the reader sends one request to MSC3266's unstable path and none to
    /// `/v1/room_summary`, and reads the room from the answer; advertising v1.15, it sends the stable request only.
    @Test(.reservedServerSlots(1))
    func unstableSummaryUsesTheUnstablePath() async throws {
        try await DirectoryScenario.with(suite: "ag-links-summary-gate") { scenario in
            try await withProxy(for: scenario.instance, clock: .virtual) { proxy in
                // Arrange
                let room = try await scenario.createPublicRoom(name: "Gate Room")
                let device = OwnDevice(user: scenario.bob.userID, device: scenario.bob.deviceID, account: try AccountKey("00112233445566778899aabbccddeeff"))
                let reader = DirectoryReader(device: device, sender: try AccountSender(base: proxy.url, account: scenario.bob))
                _ = try await proxy.addRule(
                    ProxyMatch(path: "^/_matrix/client/versions$"),
                    .rewrite([.set(path: "versions", value: ["v1.14"]), .set(path: "unstable_features", value: ["im.nheko.summary": true])]))
                let unstableMark = try await proxy.logMark()

                // Act
                let unstable = try await reader.summary(of: .room(room), via: [])
                let unstablePaths = try await proxy.log(since: unstableMark).map(\.path)
                try await proxy.clearRules()
                _ = try await proxy.addRule(ProxyMatch(path: "^/_matrix/client/versions$"), .rewrite([.set(path: "versions", value: ["v1.15"])]))
                let stableMark = try await proxy.logMark()
                let stable = try await reader.summary(of: .room(room), via: [])
                let stablePaths = try await proxy.log(since: stableMark).map(\.path)

                // Assert
                #expect(unstable.id == room)
                #expect(unstable.name == UserText("Gate Room"))
                #expect(unstablePaths.filter { $0.contains("/unstable/im.nheko.summary/summary/") }.count == 1)
                #expect(unstablePaths.filter { $0.contains("/v1/room_summary/") }.isEmpty)
                #expect(stable == unstable)
                #expect(stablePaths.filter { $0.contains("/v1/room_summary/") }.count == 1)
                #expect(stablePaths.filter { $0.contains("/im.nheko.summary/") }.isEmpty)
            }
        }
    }
}
