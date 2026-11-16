import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The keys a repaired Olm channel owes go out by themselves (EI 1.15, C37; the audit's B-2), against tuwunel and nio.
/// A repair resets the peer device's shares of the room's active session to `pending`; before, only this account's next
/// send in that room handed them out, so a person who did not write again left the peer unable to read what was sent.
@Suite(.scratchDirectory)
struct RepairedChannelSharesIntegrationTests {
    /// Alice writes once, so Bob's nio device holds her session. The Mac then loses its Olm sessions, and Bob's next room
    /// key arrives over the session the Mac no longer has: the Mac repairs the channel (one claim, `m.dummy`). Alice sends
    /// nothing more, and nio still receives her session's key again over the new channel, after the dummy.
    /// Level L1 (tuwunel, nio).
    @Test
    func aRepairedChannelGetsTheKeysItOwesWithoutAnotherSend() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let nio = try await scenario.nio(bob)
            let room = try await scenario.encryptedRoom(createdBy: nio)
            let device = scenario.device
            let sent = try await device.withEngine { engine in
                try await SendDriver(device: device, engine: engine).send(try .text("before the loss"), to: room).sent()
            }
            try await nio.syncOnce()
            _ = try await nio.waitForMessage(body: "before the loss")
            let session = try #require(try await device.outboundSession(of: room)).sessionId.rawValue
            let before = Self.roomKeys(of: session, in: nio)
            try await ShareInspection.deleteOlmSessions(in: device.store)
            _ = try await nio.peer.send("ext_ei_rotate", ["room": .string(room.rawValue)])
            try await nio.sendText("after the loss", to: room)

            // Act
            let repaired = try await device.sync()
            try await device.settle()
            try await nio.syncOnce()
            _ = try await nio.peer.waitForEvent(named: "to_device") { data in (try? data.decode(String.self, at: "type")) == "DummyEvent" }
            let after = Self.roomKeys(of: session, in: nio)

            // Assert
            await nio.stop()
            #expect(sent.encrypted.session.sessionId.rawValue == session)
            #expect(repaired.summary.undecryptable == 1)
            #expect(before == 1)
            #expect(after == 2, "the repaired channel's key waits for Alice's next send")
        }
    }

    /// How many room keys of `session` from Alice nio has received.
    static func roomKeys(of session: String, in nio: NioPeer) -> Int {
        nio.peer.events(named: "to_device").filter { event in
            (try? event.data.decode(String.self, at: "type")) == "RoomKeyEvent"
                && (try? event.data.member("content").decode(String.self, at: "session_id")) == session
        }.count
    }
}
