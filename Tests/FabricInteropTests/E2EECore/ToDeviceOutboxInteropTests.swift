import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The to-device outbox against vodozemac 0.10 as the receiving device (C37; EI 1.15, level L2).
@Suite(.serialized, .scratchDirectory) struct ToDeviceOutboxInteropTests {
    /// The process that froze an Olm-encrypted `m.room_key` (its session successor committed with the
    /// request) is killed after the server stored the `PUT` but before the answer was recorded. The next
    /// owner sends byte-identical bytes under the same transaction ID instead of encrypting again; vodozemac
    /// creates its inbound session from that ciphertext and reads the room key, and refuses the same
    /// pre-key message a second time, so the server's deduplication is all a retry relies on. Fabric's next
    /// message on the session decrypts in vodozemac too: the ratchet advanced exactly once per message.
    @Test func killAfterOlmAdvanceResendsIdenticalCiphertext() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let server = ToDeviceServer()
            let device = try await CoreDevice.create(sender: server, oneTimeKeys: 1)
            let bob = try await VodozemacDevice.create(oracle, user: try UserId("@bob:fabric.test"), device: try DeviceId("BOBDEVICE"), oneTimeKeys: 1)
            let fabric = try await device.keys()
            let oneTimeKey = try #require(bob.oneTimeKeys.first)
            let outbox = ToDeviceOutbox(creator: device.creator)
            let recipient = bob.recipient
            let roomKey: JSONValue = ["algorithm": "m.megolm.v1.aes-sha2", "room_id": "!room:fabric.test", "session_id": "first"]
            let roomKeyType = try EventType("m.room_key")
            try await device.write { txn throws(StoreFailure) in
                guard case .found(let account) = try OlmAccountStore.account(in: txn),
                    case .established = try OlmSessionManager.establish(with: recipient.curve25519, oneTimeKey: oneTimeKey, account: account, in: &txn)
                else {
                    throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "no session"))
                }
                _ = try outbox.sendEncrypted(type: roomKeyType, content: roomKey, to: [recipient], in: &txn)
            }
            server.holdNextPut()

            // Act
            try await device.run(untilSignalled: server.held)
            try await device.settle()
            try await device.write { txn throws(StoreFailure) in
                _ = try outbox.sendEncrypted(type: roomKeyType, content: ["session_id": "second"], to: [recipient], in: &txn)
            }
            try await device.settle()
            let puts = server.puts
            let first = try Self.message(in: try #require(puts.first), for: bob)
            let created = try await oracle.inbound(
                to: OracleAccount(handle: bob.account, identityKey: bob.curve25519, oneTimeKeys: bob.oneTimeKeys),
                from: fabric.curve25519, body: first.bytes, isolation: .inPlace)
            let replayed = try await oracle.inbound(
                to: OracleAccount(handle: bob.account, identityKey: bob.curve25519, oneTimeKeys: bob.oneTimeKeys),
                from: fabric.curve25519, body: first.bytes, isolation: .copy)
            let next = try Self.message(in: try #require(puts.last), for: bob)
            let nextDecision = try await oracle.decrypt(try created.handle(), type: next.type, body: next.bytes, isolation: .inPlace)

            // Assert
            #expect(puts.count == 3)
            #expect(puts[0] == puts[1])
            #expect(puts[2].target != puts[0].target)
            guard case .accepted(let plaintext?, _) = created, case .accepted(let nextPlaintext?, _) = nextDecision else {
                Issue.record("vodozemac refused Fabric's messages: \(created), \(nextDecision)")
                return
            }
            let payload = try JSONDocument.parse(plaintext).root
            #expect(try payload.decode(String.self, at: "type") == "m.room_key")
            #expect(try payload.member("content").decode(String.self, at: "session_id") == "first")
            #expect(try payload.decode(String.self, at: "recipient") == "@bob:fabric.test")
            #expect(try payload.member("recipient_keys").decode(String.self, at: "ed25519") == bob.ed25519.base64)
            #expect(try payload.member("keys").decode(String.self, at: "ed25519") == fabric.ed25519.base64)
            #expect(try JSONDocument.parse(nextPlaintext).root.member("content").decode(String.self, at: "session_id") == "second")
            guard case .refused = replayed else {
                Issue.record("vodozemac accepted the same pre-key message twice")
                return
            }
        }
    }

    /// The Olm message addressed to `recipient` in a recorded `PUT` body.
    private static func message(in put: ToDevicePutRecord, for recipient: VodozemacDevice) throws -> OlmCiphertext {
        let entry = try JSONDocument.parse(put.body).root.member("messages").member(JSONKey(recipient.user.rawValue))
            .member(JSONKey(recipient.device.rawValue)).member("ciphertext").member(JSONKey(recipient.curve25519.base64))
        let type = try OlmMessageType(wire: Int(try entry.decode(Int64.self, at: "type")))
        return try OlmCiphertext(type: type, base64: try entry.decode(String.self, at: "body"))
    }
}
