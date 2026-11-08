import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricTestScratchTesting
import FabricTestServer
import Testing

/// Room keys across a handover (backbone 2.6; EI 1.17, 1.18; C39) on the in-process `HostRig`: a key share interrupted
/// by a handover still ends in a decryptable event. A to-device batch interrupted by a kill losing no key (C40) is
/// CryptoEffectsCrashMatrixTests' in process, at every to-device event of the batch.
@Suite(.scratchDirectory)
struct KeyDeliverySystemTests {
    /// C39: the owning agent sends an encrypted message into a room with Bob, whose device it has no Olm session with;
    /// the server holds its `/keys/claim` unanswered. An app launches while the claim is held and takes the account
    /// over, which withdraws the agent's held claim; the hold ends only once the app owns. Once the rig settled, Bob
    /// decrypts the message, the server holds it exactly once, Alice's device had one claim answered in all (the
    /// app's; the agent's was withdrawn unanswered) and Bob's device holds one Olm session.
    @Test func handoverDuringHeldClaimSendsDecryptableEvent() async throws {
        try await HostRig.with(named: "held-claim") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let agent = try await rig.launch(.agent)
            let alice = try await rig.signIn("alice", through: agent)
            let first = try await agent.waitForOwning(alice.key)
            let bob = try InProcessPeer(connection: rig.server, account: try rig.model.registerUser("bob"))
            try await bob.uploadKeys(oneTimeKeys: 5)
            let room = try await bob.createRoom(inviting: [alice.user.userId])
            try await rig.time.settle()
            try await agent.command("submit", ["account": .string(alice.key.rawValue), "membership": ["room": .string(room.rawValue), "action": "join"]])
            try await rig.time.settle()
            _ = try await bob.sync()
            let claim = RequestPattern(.post, "/_matrix/client/v3/keys/claim")
            rig.server.hold(claim)
            try await agent.submitText("sent across the handover", to: room, account: alice.key)
            _ = await rig.server.awaitRequest(claim)
            try await rig.time.settle()
            let heldByTheAgent = rig.server.exchanges(matching: claim).map(\.disposition)

            // Act
            let app = try await rig.launch(.app)
            let next = try await app.waitForOwning(alice.key, after: first)
            try await rig.time.settle()
            rig.server.release(claim)
            try await rig.time.settle()
            _ = try await bob.sync()
            let received = await bob.messages(in: room).filter { $0.sender == alice.user.userId.rawValue && $0.isEncrypted }
            let stored = rig.model.timeline(of: room).filter { $0.sender == alice.user.userId.rawValue && $0.type == "m.room.encrypted" }
            let claims = rig.server.exchanges(matching: claim).map(\.disposition)
            let counts = await bob.counts

            // Assert
            #expect(heldByTheAgent == [.parked])
            #expect(next == first + 1)
            #expect(received.map(\.body) == ["sent across the handover"])
            #expect(stored.count == 1)
            #expect(received.map(\.eventId) == stored.map(\.eventId))
            #expect(claims.first == .withdrawn)
            #expect(Array(claims.dropFirst()) == [.answered(status: 200, by: .route("model.keys"))])
            #expect(counts.olmSessionsCreated == 1)
        }
    }
}
