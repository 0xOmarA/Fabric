import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// Every path into the decryption service decrypts the same way (EI 1.20; C74, UTD 12), with vodozemac 0.10
/// encrypting the room events and sharing the keys over Olm (level L2).
@Suite(.serialized, .scratchDirectory) struct DecryptionPathInteropTests {
    /// C74 (count variant of the `coldStartZeroDecryptions` benchmark): 5,000 events decrypted once are read back
    /// after a relaunch with zero Megolm decryptions: the prepare stage skips them, re-applying the re-requested
    /// batch finds every result already stored, and the reader serves every payload from its sealed row.
    @Test func coldStartPerformsZeroDecryptions() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let room = try RoomId("!room:fabric.test")
            let bob = try UserId("@bob:fabric.test")
            let device = try await DecryptionDevice.create()
            let groups = try await VodozemacGroup.create(oracle, count: 50)
            let sender = try await OlmKeySender.connect(oracle, user: bob, device: try DeviceId("BOBDEVICE"), to: device, oneTimeKey: 0)
            var keys: [JSONValue] = []
            for group in groups {
                keys.append(try await sender.event("m.room_key", group.roomKey(room: room)))
            }
            _ = try await device.applyToDevice(keys)
            let plans = try (0..<5_000).map { index in
                MegolmEvents.Plan(
                    group: groups[index % groups.count], id: try EventId("$c\(index):fabric.test"), sender: bob,
                    payload: MegolmEvents.text("message \(index)", room: room))
            }
            let built = try await MegolmEvents.encrypt(plans, with: oracle)
            let refs = try await device.store(built, in: room)
            var firstLaunch = 0
            for start in stride(from: 0, to: refs.count, by: 500) {
                firstLaunch += try await device.decrypt(Array(refs[start..<start + 500]), in: room).decrypted
            }
            let relaunched = device.relaunchedIngest()

            // Act
            let prepared = try await relaunched.decryption.preDecrypt(refs, room: room, readers: device.core.readers)
            let reapplied = try await device.decrypt(refs, in: room, prepared: prepared, with: relaunched)
            let contents = try await device.core.read { snapshot throws(StoreFailure) in
                let reader = DecryptedPayloadReader()
                var bytes: [[UInt8]] = []
                for ref in refs {
                    guard case .decrypted(let decrypted) = try reader.read(ref.nid, in: snapshot),
                        let contents = try? decrypted.payload.contents()
                    else {
                        continue
                    }
                    bytes.append(contents.content.bytes)
                }
                return bytes
            }

            // Assert
            #expect(firstLaunch == 5_000)
            #expect(device.ingest.decryption.meter.megolmDecryptions == 5_000)
            #expect(prepared.count == 0)
            #expect(reapplied.alreadyDecrypted == 5_000)
            #expect(relaunched.decryption.meter.megolmDecryptions == 0)
            #expect(contents == built.map(\.payload.contentBytes))
        }
    }

    /// UTD 12 (weaker scope: DC's sync engine, `/relations` and `/context` paths arrive in W5.2 and W6.1, so each
    /// path is one transaction handing its events with the container room, as DC does; the proxy that strips
    /// `room_id` from bundled events is replaced by a bundled event whose envelope carries no room): a thread
    /// reply, an edit and a bundled latest event decrypt in the container room with the encrypted `m.relates_to`
    /// removed and the rest of the content kept; a payload naming another room is `invalid(.roomMismatch)`; and
    /// redacting the edit deletes its plaintext, so it reads as no record afterwards.
    @Test func threadEditRedactionDecryptFromSyncRelationsAndContext() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let room = try RoomId("!room:fabric.test")
            let bob = try UserId("@bob:fabric.test")
            let device = try await DecryptionDevice.create()
            let group = try #require(try await VodozemacGroup.create(oracle, count: 1).first)
            let sender = try await OlmKeySender.connect(oracle, user: bob, device: try DeviceId("BOBDEVICE"), to: device, oneTimeKey: 0)
            _ = try await device.applyToDevice([try await sender.event("m.room_key", group.roomKey(room: room))])
            let root = try EventId("$root:fabric.test")
            let thread: JSONValue = ["rel_type": "m.thread", "event_id": root.jsonValue()]
            let replace: JSONValue = ["rel_type": "m.replace", "event_id": root.jsonValue()]
            let plans = [
                MegolmEvents.Plan(group: group, id: root, sender: bob, payload: MegolmEvents.text("root", room: room)),
                MegolmEvents.Plan(
                    group: group, id: try EventId("$reply:fabric.test"), sender: bob,
                    payload: Self.payload(["msgtype": "m.text", "body": "in thread", "m.relates_to": thread], room: room)),
                MegolmEvents.Plan(
                    group: group, id: try EventId("$edit:fabric.test"), sender: bob,
                    payload: Self.payload(
                        ["msgtype": "m.text", "body": "* fixed", "m.new_content": ["msgtype": "m.text", "body": "fixed"], "m.relates_to": replace],
                        room: room)),
                MegolmEvents.Plan(
                    group: group, id: try EventId("$latest:fabric.test"), sender: bob,
                    payload: Self.payload(["msgtype": "m.text", "body": "latest", "m.relates_to": thread], room: room)),
                MegolmEvents.Plan(
                    group: group, id: try EventId("$foreign:fabric.test"), sender: bob,
                    payload: MegolmEvents.text("elsewhere", room: try RoomId("!other:fabric.test"))),
            ]
            let built = try await MegolmEvents.encrypt(plans, with: oracle)
            let refs = try await device.store(built, in: room)
            let decryption = device.ingest.decryption

            // Act
            let sync = try await device.decrypt([refs[0], refs[2]], in: room)
            let relations = try await device.decrypt([refs[1]], in: room)
            let context = try await device.decrypt([refs[3], refs[4], refs[0]], in: room)
            let editBeforeRedaction = try await device.contents(of: refs[2])
            try await device.core.write { txn throws(StoreFailure) in
                try decryption.eventRedacted(refs[2].nid, room: room, event: refs[2].id, in: &txn)
            }
            device.events.remove(refs[2].nid)

            // Assert
            #expect(sync.decrypted == 2)
            #expect(relations.decrypted == 1)
            #expect(context.decrypted == 1)
            #expect(context.alreadyDecrypted == 1)
            #expect(context.undecryptable == [.invalid(.roomMismatch): 1])
            #expect(try await device.contents(of: refs[1])?.content.bytes == Self.bytes(["msgtype": "m.text", "body": "in thread"]))
            #expect(try await device.contents(of: refs[3])?.content.bytes == Self.bytes(["msgtype": "m.text", "body": "latest"]))
            #expect(
                editBeforeRedaction?.content.bytes
                    == Self.bytes(["msgtype": "m.text", "body": "* fixed", "m.new_content": ["msgtype": "m.text", "body": "fixed"]]))
            guard case .noRecord = try await device.read(refs[2]) else {
                Issue.record("the redacted edit still has a decryption record")
                return
            }
        }
    }

    /// A payload of `room` with `content`.
    static func payload(_ content: JSONValue, room: RoomId) -> JSONValue {
        ["type": "m.room.message", "content": content, "room_id": room.jsonValue()]
    }

    /// The compact bytes of `value`.
    static func bytes(_ value: JSONValue) -> [UInt8] {
        value.encoded()
    }
}
