import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Room keys across processes (backbone 2.6; EI 1.17, 1.18; C39): a key share interrupted by a handover still ends in a
/// decryptable event. A to-device batch interrupted by a kill losing no key (C40) is CryptoEffectsCrashMatrixTests' in
/// process, at every to-device event of the batch.
@Suite(.serialized, .scratchDirectory)
struct KeyDeliverySystemTests {
    /// C39: the owning agent sends an encrypted message to a room with nio, whose device it has no Olm session with; the
    /// proxy forwards its `/keys/claim` and holds the answer. An app launches while the claim is held and takes over;
    /// the held answer is released only after. nio decrypts the message, which the server holds once.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func handoverDuringHeldClaimSendsDecryptableEvent() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signIn("claim", through: agent)
            try await agent.waitForOwning(account.key)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
            _ = try await bob.peer.send("start_sync", ["timeout_ms": 1_000])
            try await scenario.proxy.addRule(.exactPath("/_matrix/client/v3/keys/claim"), .hold(name: "claim", until: .release), times: 1)
            try await agent.submitText("sent across the handover", to: room, account: account.key)
            try await eventually("the agent's claim is held", timeout: .seconds(60)) {
                try await scenario.proxy.pending().holds.contains("claim")
            }

            // Act
            let app = try await scenario.launch(.app)
            try await app.waitForOwning(account.key)
            try await scenario.proxy.release(name: "claim")
            let received = try await bob.waitForMessage(body: "sent across the handover")
            let stored = try await scenario.serverMessages(in: room, as: bob.account).filter { event in
                (try? event.decode(String.self, at: "sender")) == account.user.userID.rawValue
                    && (try? event.decode(String.self, at: "type")) == "m.room.encrypted"
            }

            // Assert
            #expect(try received.data.decode(Bool.self, at: "decrypted"))
            #expect(stored.count == 1)
            #expect(try received.data.decode(String.self, at: "event_id") == stored.first?.decode(String.self, at: "event_id"))
        }
    }
}
