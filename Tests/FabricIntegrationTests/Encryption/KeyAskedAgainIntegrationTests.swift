import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// A colleague's device that had the key of alice's message and lost it asks alice's device for it again, against tuwunel
/// and nio (the owner's report 9, 2026-11-22: a colleague could not read a message sent from Fabric). The specification has
/// a client whose Olm channel broke ask the devices of the user that used the session, and other clients send the key
/// again to a device they had sent it to; Fabric repairs the channel to that device and sends its keys again.
@Suite(.scratchDirectory)
struct KeyAskedAgainIntegrationTests {
    /// Bob's laptop reads alice's message, drops its key and asks alice's device for it. After alice's device takes the
    /// request in and its work settles, the laptop holds the message's key again.
    @Test
    func aRecipientThatLostTheKeyAndAsksGetsItAgain() async throws {
        try await EncryptionScenario.with(policy: StoredSharingPolicy()) { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let laptop = try await scenario.nio(bob)
            try await laptop.syncOnce()
            let room = try await scenario.encryptedRoom(createdBy: laptop)
            try await scenario.device.settle()
            let device = scenario.device
            let sent = try await device.withEngine { engine in
                try await SendDriver(device: device, engine: engine).send(try .text("read me twice"), to: room).sent()
            }
            try await laptop.syncOnce()
            _ = try await laptop.waitForMessage(body: "read me twice")
            let session = sent.encrypted.session.sessionId.rawValue
            let ask: JSONValue = [
                "room": .string(room.rawValue), "session_id": .string(session), "user_id": .string(scenario.alice.userID.rawValue),
                "device_id": .string(scenario.alice.deviceID.rawValue), "request_id": "ask-again-1",
            ]

            // Act
            let dropped = try await laptop.peer.send("ext_ei_lose_and_ask", ask)
            let lostAtFirst = try await Self.holds(laptop, room: room, session: session)
            try await device.sync()
            try await device.settle()
            try await laptop.syncOnce()
            try await laptop.syncOnce()
            let readsAgain = try await Self.holds(laptop, room: room, session: session)

            // Assert
            await laptop.stop()
            #expect(try dropped.decode(Int.self, at: "dropped") == 1)
            #expect(!lostAtFirst)
            #expect(readsAgain)
        }
    }

    /// Whether the peer holds the inbound Megolm session `session` of `room` now.
    private static func holds(_ peer: NioPeer, room: RoomId, session: String) async throws -> Bool {
        let answer = try await peer.peer.send("ext_ei_holds_session", ["room": .string(room.rawValue), "session_id": .string(session)])
        return try answer.decode(Bool.self, at: "held")
    }
}

extension KeyAskedAgainIntegrationTests {
    /// The same for a key alice's device has already replaced (the lead's item 2 of 2026-11-23): bob's laptop reads the
    /// first message, alice's device moves to a new key for the second, and the laptop drops the FIRST key and asks for
    /// it. A replaced key is kept for a week for the devices it was sent to, so the laptop holds it again.
    @Test
    func aRecipientThatLostAReplacedKeyAndAsksGetsItAgain() async throws {
        try await EncryptionScenario.with(policy: StoredSharingPolicy()) { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let laptop = try await scenario.nio(bob)
            try await laptop.syncOnce()
            let room = try await scenario.encryptedRoom(createdBy: laptop)
            try await scenario.device.settle()
            let device = scenario.device
            let first = try await device.withEngine { engine in
                try await SendDriver(device: device, engine: engine).send(try .text("under the first key"), to: room).sent()
            }
            try await laptop.syncOnce()
            _ = try await laptop.waitForMessage(body: "under the first key")
            try await device.store.write { txn throws(StoreFailure) in
                guard case .interned(let nid) = try txn.lookup(room) else {
                    return
                }
                try OutboundMegolmStore.markRetiring(room: nid, in: &txn)
            }
            let second = try await device.withEngine { engine in
                try await SendDriver(device: device, engine: engine).send(try .text("under the second key"), to: room).sent()
            }
            try await laptop.syncOnce()
            _ = try await laptop.waitForMessage(body: "under the second key")
            let session = first.encrypted.session.sessionId.rawValue
            let ask: JSONValue = [
                "room": .string(room.rawValue), "session_id": .string(session), "user_id": .string(scenario.alice.userID.rawValue),
                "device_id": .string(scenario.alice.deviceID.rawValue), "request_id": "ask-again-replaced",
            ]

            // Act
            let dropped = try await laptop.peer.send("ext_ei_lose_and_ask", ask)
            let lostAtFirst = try await Self.holds(laptop, room: room, session: session)
            try await device.sync()
            try await device.settle()
            try await laptop.syncOnce()
            try await laptop.syncOnce()
            let heldAgain = try await Self.holds(laptop, room: room, session: session)

            // Assert
            await laptop.stop()
            #expect(second.encrypted.session != first.encrypted.session)
            #expect(try dropped.decode(Int.self, at: "dropped") == 1)
            #expect(!lostAtFirst)
            #expect(heldAgain)
        }
    }
}
