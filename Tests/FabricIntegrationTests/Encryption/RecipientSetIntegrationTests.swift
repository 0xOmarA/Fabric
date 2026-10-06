import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The recipient set of a share against tuwunel and nio (C38; EI 1.14, 1.17): a list older than seven days is
/// queried again before sharing, and an invitee is a recipient of the first message.
@Suite(.scratchDirectory)
struct RecipientSetIntegrationTests {
    /// Bob's list was queried for the first message; bob then logs in a second device, and no sync tells Fabric.
    /// Eight days of homeserver time later (the list's validation moved back), the next message re-queries bob
    /// before sharing, so the second device receives the key and decrypts the message. Level L1 (tuwunel, nio).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func staleDeviceListRevalidatedBeforeShare() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let nio = try await scenario.nio(bob)
            let room = try await scenario.encryptedRoom(createdBy: nio)
            let device = scenario.device
            let first = try await device.withEngine { engine in
                try await SendDriver(device: device, engine: engine).send(try .text("to bob's first device"), to: room).sent()
            }
            let bobsSecond = try await scenario.secondDevice(of: bob)
            let secondNio = try await scenario.nio(bobsSecond)
            try await secondNio.syncOnce()
            try await EncryptionInspection.ageListValidation(of: bob.userID, byDays: 8, in: device.store)
            let queriesBefore = scenario.sender.requests(.queryKeys).count

            // Act
            let second = try await device.withEngine { engine in
                try await SendDriver(device: device, engine: engine).send(try .text("to both devices"), to: room).sent()
            }
            try await secondNio.syncOnce()
            let received = try await secondNio.waitForMessage(body: "to both devices")

            // Assert
            await nio.stop()
            await secondNio.stop()
            #expect(scenario.sender.requests(.queryKeys).count == queriesBefore + 1)
            #expect(second.encrypted.session == first.encrypted.session)
            #expect(
                try await EncryptionInspection.shares(of: second.encrypted.session, in: device.store)
                    == [bob.deviceID.rawValue: 3, bobsSecond.deviceID.rawValue: 3])
            #expect(try received.data.decode(Bool.self, at: "decrypted"))
        }
    }

    /// Fabric creates an encrypted DM with bob invited and sends its first message at once, before bob joins: the
    /// invitee is a recipient (history visibility `shared`), bob's device gets the key, and after joining nio
    /// decrypts the message from the room's history. Level L1 (tuwunel, nio).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func dmMessageSentImmediatelyAfterCreateIncludesInvitee() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let nio = try await scenario.nio(bob)
            try await nio.syncOnce()
            let created = try await scenario.raw(
                .post, "/_matrix/client/v3/createRoom",
                body: [
                    "preset": "trusted_private_chat", "is_direct": true, "invite": [.string(bob.userID.rawValue)],
                    "initial_state": [["type": "m.room.encryption", "state_key": "", "content": ["algorithm": "m.megolm.v1.aes-sha2"]]],
                ],
                as: scenario.alice)
            let room = try RoomId(try JSONDocument.parse(created.encoded()).root.decode(String.self, at: "room_id"))
            try await scenario.device.sync()
            let device = scenario.device

            // Act
            let sent = try await device.withEngine { engine in
                try await SendDriver(device: device, engine: engine).send(try .text("first words in the DM"), to: room).sent()
            }
            try await nio.syncOnce()
            try await nio.join(room)
            let history = try await nio.peer.send("room_messages", ["room": .string(room.rawValue), "limit": 20])
            let received = try #require(
                try history.member("events").elements().first { (try? $0.decode(String.self, at: "event_id")) == sent.event.rawValue })

            // Assert
            await nio.stop()
            #expect(sent.outcome == .allDevices)
            #expect(try await EncryptionInspection.shares(of: sent.encrypted.session, in: device.store) == [bob.deviceID.rawValue: 3])
            #expect(try received.decode(String.self, at: "body") == "first words in the DM")
            #expect(try received.decode(Bool.self, at: "decrypted"))
        }
    }
}
