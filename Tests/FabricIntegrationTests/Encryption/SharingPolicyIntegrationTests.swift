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

/// The sharing policy against tuwunel and nio (C64, C69; EI 1.14, 1.18): cross-signing identities published and
/// replaced by the EI trust extension of the nio peer (`ext_ei_trust.py`, pyca/cryptography keys over nio's
/// canonical JSON), and device keys substituted by the fault proxy.
///
/// Identity pins are the trust graph's (W7.3); these tests write the verified and changed pins themselves where the
/// trust graph will, so the policy's reading of them is what is tested (weaker oracle: the pin transitions).
@Suite(.scratchDirectory)
struct SharingPolicyIntegrationTests {
    /// Bob publishes a cross-signing identity, signs his first device and not his second, and alice verified him.
    /// A message's key reaches the cross-signed device, which decrypts it; the unsigned device gets an
    /// `m.room_key.withheld` notice with code `m.unverified` instead, which nio receives, and cannot decrypt the
    /// message (a device injected by a server gets nothing). Level L1 (tuwunel, nio; cross-signing by the EI
    /// extension, weaker oracle for the pin).
    @Test
    func uncrossSignedDeviceOfVerifiedUserWithheld() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let nio = try await scenario.nio(bob)
            try await nio.syncOnce()
            _ = try await nio.peer.send("ext_ei_xsign_bootstrap", .object(JSONObject()))
            _ = try await nio.peer.send("ext_ei_xsign_sign_device", ["device_id": .string(bob.deviceID.rawValue)])
            let unsigned = try await scenario.secondDevice(of: bob)
            let unsignedNio = try await scenario.nio(unsigned)
            try await unsignedNio.syncOnce()
            let room = try await scenario.encryptedRoom(createdBy: nio)
            try await scenario.device.settle()
            try await EncryptionInspection.pinVerified(bob.userID, in: scenario.device.store)
            let device = scenario.device

            // Act
            let sent = try await device.withEngine { engine in
                try await SendDriver(device: device, engine: engine).send(try .text("for cross-signed devices only"), to: room).sent()
            }
            try await nio.syncOnce()
            try await unsignedNio.syncOnce()
            let received = try await nio.waitForMessage(body: "for cross-signed devices only")
            let notice = try await unsignedNio.peer.waitForEvent(named: "to_device") { data in
                (try? data.member("source").decode(String.self, at: "type")) == "m.room_key.withheld"
            }
            let undecryptable = try await unsignedNio.peer.waitForEvent(named: "undecryptable") { data in
                (try? data.decode(String.self, at: "event_id")) == sent.event.rawValue
            }

            // Assert
            await nio.stop()
            await unsignedNio.stop()
            #expect(sent.outcome == .withheldFrom([WithheldDevice(user: bob.userID, target: .device(unsigned.deviceID), code: .unverified)]))
            #expect(
                try await EncryptionInspection.shares(of: sent.encrypted.session, in: device.store)
                    == [bob.deviceID.rawValue: 3, unsigned.deviceID.rawValue: 4])
            #expect(try received.data.decode(Bool.self, at: "decrypted"))
            let content = try notice.data.member("source").member("content")
            #expect(try content.decode(String.self, at: "code") == "m.unverified")
            #expect(try content.decode(String.self, at: "session_id") == sent.encrypted.session.sessionId.rawValue)
            #expect(try undecryptable.data.decode(String.self, at: "event_id") == sent.event.rawValue)
        }
    }

    /// After bob's device received a session's key, the proxy rewrites `/keys/query` to list the same device ID
    /// with other, validly self-signed keys. Fabric keeps the first keys and marks the device; the next message
    /// rotates the session (the device that held the key no longer qualifies) and shares the new one with nobody:
    /// no room key goes out, and nio cannot decrypt the message. The device is never left out silently: the message
    /// records it among the devices whose keys don't check out, and the log names it (the owner's report 9). Level L1
    /// (tuwunel, nio, proxy).
    @Test
    func serverChangedDeviceKeysRefused() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let nio = try await scenario.nio(bob)
            let room = try await scenario.encryptedRoom(createdBy: nio)
            let device = scenario.device
            let first = try await device.withEngine { engine in
                try await SendDriver(device: device, engine: engine).send(try .text("before the substitution"), to: room).sent()
            }
            let original = try await device.devices(of: bob.userID)
            let forged = try await nio.peer.send(
                "ext_ei_forge_device_keys", ["user_id": .string(bob.userID.rawValue), "device_id": .string(bob.deviceID.rawValue)])
            _ = try await scenario.proxy.addRule(
                ProxyMatch(method: .post, path: "^/_matrix/client/v3/keys/query$"),
                .rewrite([.set(path: "device_keys/\(bob.userID.rawValue)/\(bob.deviceID.rawValue)", value: try forged.member("device_keys").value())]))
            try await EncryptionInspection.markDirty(bob.userID, device: device)

            // Act
            let (second, lines) = try await LogTap.listen { tap in
                let second = try await device.withEngine { engine in
                    try await SendDriver(device: device, engine: engine).send(try .text("after the substitution"), to: room).sent()
                }
                return (second, tap.records.filter { $0.category == .crypto }.map(\.publicText))
            }
            let left = try await device.store.read { snapshot throws(StoreFailure) in
                try WithheldShareRecord.devices(of: second.encrypted.session.sessionId, in: snapshot).map { share in
                    if case .device(let id) = share.target { "\(id.rawValue):\(share.reason)" } else { "*:\(share.reason)" }
                }
            }
            try await nio.syncOnce()
            let undecryptable = try await nio.peer.waitForEvent(named: "undecryptable") { data in
                (try? data.decode(String.self, at: "event_id")) == second.event.rawValue
            }

            // Assert
            await nio.stop()
            let stored = try await device.devices(of: bob.userID)
            #expect(stored.map(\.conflict) == [.serverChangedKeys])
            #expect(stored.map(\.curve25519) == original.map(\.curve25519))
            #expect(second.encrypted.session != first.encrypted.session)
            #expect(try await EncryptionInspection.shares(of: second.encrypted.session, in: device.store).isEmpty)
            #expect(try await scenario.puts(containing: "/sendToDevice/m.room.encrypted/").count == 1)
            #expect(try undecryptable.data.decode(String.self, at: "event_id") == second.event.rawValue)
            #expect(left == ["\(bob.deviceID.rawValue):listedWrongly"])
            #expect(lines.contains("device \(bob.deviceID.rawValue) of \(bob.userID.rawValue) got no key for this message: its keys don't check out"))
        }
    }

    /// Bob's identity, verified by alice, is replaced; two sends one after the other are both blocked with
    /// `verifiedIdentityChanged([bob])` and nothing goes out for either. Once alice verifies the new identity,
    /// both go out in their order and nio decrypts them in that order (C69). Level L1 (tuwunel, nio; weaker
    /// oracle for the pins, which the test writes in place of the trust graph, and for the room lane's order,
    /// which the test keeps in place of DC's send kind).
    @Test
    func blockedSendsQueueInOrderAndDeliverAfterAcknowledge() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let nio = try await scenario.nio(bob)
            try await nio.syncOnce()
            _ = try await nio.peer.send("ext_ei_xsign_bootstrap", .object(JSONObject()))
            _ = try await nio.peer.send("ext_ei_xsign_sign_device", ["device_id": .string(bob.deviceID.rawValue)])
            let room = try await scenario.encryptedRoom(createdBy: nio)
            let device = scenario.device
            try await device.settle()
            try await EncryptionInspection.pinVerified(bob.userID, in: device.store)
            _ = try await nio.peer.send("ext_ei_xsign_bootstrap", ["password": .string(bob.password)])
            _ = try await nio.peer.send("ext_ei_xsign_sign_device", ["device_id": .string(bob.deviceID.rawValue)])
            try await device.sync()
            try await device.settle()
            try await EncryptionInspection.pinVerifiedThenChanged(bob.userID, in: device.store)
            let firstSend = IntentID.random()
            let secondSend = IntentID.random()
            let first = try OutgoingContent.text("first in the lane")
            let second = try OutgoingContent.text("second in the lane")

            // Act
            let outcome = try await device.withEngine { engine in
                let driver = SendDriver(device: device, engine: engine)
                let blockedFirst = try await driver.send(first, to: room, send: firstSend)
                let blockedSecond = try await driver.send(second, to: room, send: secondSend)
                let sentWhileBlocked = try await scenario.puts(containing: "/send/").count
                try await EncryptionInspection.pinVerified(bob.userID, in: device.store)
                let sentFirst = try await driver.send(first, to: room, send: firstSend).sent()
                let sentSecond = try await driver.send(second, to: room, send: secondSend).sent()
                return BlockOutcome(
                    blocks: [blockedFirst.block, blockedSecond.block], sentWhileBlocked: sentWhileBlocked,
                    sent: [sentFirst.event.rawValue, sentSecond.event.rawValue])
            }
            try await nio.syncOnce()
            _ = try await nio.waitForMessage(body: "second in the lane")
            let delivered = nio.peer.events(named: "room_message").filter { event in
                (try? event.data.decode(String.self, at: "body")).map { $0.hasSuffix("in the lane") } ?? false
            }

            // Assert
            await nio.stop()
            #expect(outcome.blocks == [.verifiedIdentityChanged([bob.userID]), .verifiedIdentityChanged([bob.userID])])
            #expect(outcome.sentWhileBlocked == 0)
            #expect(try delivered.map { try $0.data.decode(String.self, at: "event_id") } == outcome.sent)
            #expect(try delivered.map { try $0.data.decode(Bool.self, at: "decrypted") } == [true, true])
        }
    }
}

/// What the blocked-sends test observed.
private struct BlockOutcome: Sendable {
    /// The blocks the two sends met.
    let blocks: [PolicyBlock?]
    /// The room-event `PUT`s seen while they were blocked.
    let sentWhileBlocked: Int
    /// The event IDs sent after the acknowledgement, in send order.
    let sent: [String]
}

/// The block of a driven send.
extension SendResult {
    /// The policy block, when the send was blocked.
    var block: PolicyBlock? {
        guard case .blocked(let block) = self else {
            return nil
        }
        return block
    }
}
