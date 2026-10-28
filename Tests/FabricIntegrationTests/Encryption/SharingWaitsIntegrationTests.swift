import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The bounded waits of `prepareShares` against tuwunel and nio (C31; EI 1.17): a slow server delays only the
/// devices behind it, and a burst of sends right after login all deliver.
@Suite(.scratchDirectory)
struct SharingWaitsIntegrationTests {

    /// Right after login, before Fabric's keys are published or bob's list queried, ten messages are sent within
    /// two seconds of each other: all ten go out on one session at indices 0 to 9, Fabric claims bob's key once,
    /// and nio decrypts every one in order. Level L1 (tuwunel, nio).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func tenMessagesInFirstTwoSecondsAfterLoginAllDeliver() async throws {
        try await EncryptionScenario.with(keys: .duringTest) { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let nio = try await scenario.nio(bob)
            let room = try await nio.createRoom(name: "burst", encryption: .encrypted, invite: [scenario.alice.userID])
            try await scenario.joinAsAlice(room)
            try await scenario.device.sync()
            let device = scenario.device
            let bodies = (1...10).map { "burst message \($0)" }

            // Act
            let sent = try await device.withEngine { engine in
                let driver = SendDriver(device: device, engine: engine)
                var sent: [SentEvent] = []
                for body in bodies {
                    sent.append(try await driver.send(try .text(body), to: room).sent())
                }
                return sent
            }
            _ = try await nio.peer.send("start_sync", ["timeout_ms": .number(JSONNumber(1_000))])
            var received: [PeerEvent] = []
            for body in bodies {
                received.append(try await nio.waitForMessage(body: body, timeout: .seconds(60)))
            }

            // Assert
            await nio.stop()
            #expect(Set(sent.map(\.encrypted.session)).count == 1)
            #expect(sent.map(\.encrypted.index) == Array(0..<10))
            #expect(scenario.sender.requests(.claimKeys).count == 1)
            #expect(try received.map { try $0.data.decode(Bool.self, at: "decrypted") } == Array(repeating: true, count: 10))
            #expect(try received.map { try $0.data.decode(String.self, at: "event_id") } == sent.map(\.event.rawValue))
        }
    }
}
