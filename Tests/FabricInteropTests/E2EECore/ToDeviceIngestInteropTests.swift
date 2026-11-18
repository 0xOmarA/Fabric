import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// `CryptoIngest.applyToDevice` on to-device batches whose Olm messages vodozemac 0.10 encrypted (EI 1.16;
/// level L2: the sender is vodozemac's `Account` and `Session`, so the messages are an independent
/// implementation's bytes).
@Suite(.serialized, .scratchDirectory) struct ToDeviceIngestInteropTests {
    /// The context of a batch of `count` events.
    private static func context(events count: Int) throws -> IngestContext {
        IngestContext(
            continuity: .incremental(since: try SyncToken("s1")), nextBatch: try SyncToken("s2"), issuedAtCommit: try CommitSeq(0),
            serverTime: .known(ServerInstant(milliseconds: 1_760_000_000_000)), toDeviceCount: count)
    }

    /// A sync response delivered twice (a crash before the position committed, C40) is applied once: the
    /// first application decrypts vodozemac's pre-key message, creates the session, consumes the one-time
    /// key and stores the room key; the second finds the message's digest, skips it before decryption, and
    /// leaves every crypto table and the intents exactly as the first left them.
    @Test func duplicatedSyncResponseIsIdempotent() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let device = try await CoreDevice.create(sender: ToDeviceServer(), oneTimeKeys: 5)
            let fabric = try await device.keys()
            let oneTimeKey = try await device.read { txn throws(StoreFailure) in try PreKeyStore.keys(.oneTime, state: .published, in: txn) }
            let bob = try await VodozemacDevice.create(oracle, user: try UserId("@bob:fabric.test"), device: try DeviceId("BOBDEVICE"), oneTimeKeys: 0)
            let session = try await bob.session(to: fabric, oneTimeKey: try #require(oneTimeKey.first).publicKey)
            let roomKey = try await bob.roomKey(room: try RoomId("!room:fabric.test"))
            let event = try await bob.encryptedEvent(type: "m.room_key", content: roomKey, over: session, to: fabric, of: device.own.user)
            let batch = try ToDeviceBatch.events([event])
            let context = try Self.context(events: 1)
            let ingest = device.ingest
            let before = try await CoreSnapshot.of(device)

            // Act
            let first = try await device.write { txn throws(StoreFailure) in try ingest.applyToDevice(batch, context: context, in: &txn) }
            let afterFirst = try await CoreSnapshot.of(device)
            let second = try await device.write { txn throws(StoreFailure) in try ingest.applyToDevice(batch, context: context, in: &txn) }
            let afterSecond = try await CoreSnapshot.of(device)

            // Assert
            #expect(first.decrypted == 1)
            #expect(first.roomKeys == 1)
            #expect(second.duplicates == 1)
            #expect(second.decrypted == 0)
            #expect(second.undecryptable == 0)
            #expect(afterSecond == afterFirst)
            #expect(afterFirst.tables.olmSessions == before.tables.olmSessions + 1)
            #expect(afterFirst.tables.inboundSessions == 1)
            #expect(afterFirst.tables.preKeys == before.tables.preKeys - 1)
            #expect(afterFirst.tables.seenDigests == 1)
        }
    }

    /// A batch whose to-device events are 2,000 key requests from another of the account's devices, their
    /// 2,000 cancellations, one request left open and, last, vodozemac's room key: the room key is stored by
    /// the same transaction, each request costs one keyed row and no work is queued for it, and every
    /// cancelled request collapses before an answer could be built, so one request stays open.
    @Test func requestBacklogDoesNotDelayRoomKey() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let device = try await CoreDevice.create(sender: ToDeviceServer(), oneTimeKeys: 5)
            let fabric = try await device.keys()
            let oneTimeKey = try await device.read { txn throws(StoreFailure) in try PreKeyStore.keys(.oneTime, state: .published, in: txn) }
            let bob = try await VodozemacDevice.create(oracle, user: try UserId("@bob:fabric.test"), device: try DeviceId("BOBDEVICE"), oneTimeKeys: 0)
            let session = try await bob.session(to: fabric, oneTimeKey: try #require(oneTimeKey.first).publicKey)
            let room = try RoomId("!room:fabric.test")
            let roomKey = try await bob.roomKey(room: room)
            let keyEvent = try await bob.encryptedEvent(type: "m.room_key", content: roomKey, over: session, to: fabric, of: device.own.user)
            let requests = (0..<2_000).map { Self.keyRequest(id: "r\($0)", action: "request", from: device.own.user) }
            let cancellations = (0..<2_000).map { Self.keyRequest(id: "r\($0)", action: "request_cancellation", from: device.own.user) }
            let open = Self.keyRequest(id: "open", action: "request", from: device.own.user)
            let batch = try ToDeviceBatch.events(requests + cancellations + [open, keyEvent])
            let context = try Self.context(events: batch.count)
            let ingest = device.ingest
            let before = try await CoreSnapshot.of(device)

            // Act
            let summary = try await device.write { txn throws(StoreFailure) in try ingest.applyToDevice(batch, context: context, in: &txn) }

            // Assert
            let after = try await CoreSnapshot.of(device)
            #expect(summary.roomKeys == 1)
            #expect(summary.plaintext == 4_001)
            #expect(after.tables.inboundSessions == 1)
            #expect(after.tables.openRequests == 1)
            #expect(after.tables.cancelledRequests == 2_000)
            #expect(after.intents - before.intents == 1)
        }
    }

    /// Room keys over vodozemac's Olm whose decrypted payload names another sender, another recipient, another recipient
    /// key or an invalid claimed key are each discarded, and only the fifth, well-formed one is stored (third test audit
    /// B7; EI 1.16): a re-addressed to-device event never files a session under the wrong sender.
    @Test func olmPayloadsThatMisnameSenderOrRecipientAreDiscarded() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let device = try await CoreDevice.create(sender: ToDeviceServer(), oneTimeKeys: 5)
            let fabric = try await device.keys()
            let oneTimeKey = try await device.read { txn throws(StoreFailure) in try PreKeyStore.keys(.oneTime, state: .published, in: txn) }
            let bob = try await VodozemacDevice.create(oracle, user: try UserId("@bob:fabric.test"), device: try DeviceId("BOBDEVICE"), oneTimeKeys: 0)
            let session = try await bob.session(to: fabric, oneTimeKey: try #require(oneTimeKey.first).publicKey)
            let room = try RoomId("!room:fabric.test")
            var events: [JSONValue] = []
            for tamper in PayloadTamper.allCases {
                let key = try await bob.roomKey(room: room)
                events.append(try await bob.encryptedEvent(type: "m.room_key", content: key, over: session, to: fabric, of: device.own.user, tampered: tamper))
            }
            let good = try await bob.roomKey(room: room)
            events.append(try await bob.encryptedEvent(type: "m.room_key", content: good, over: session, to: fabric, of: device.own.user))
            let batch = try ToDeviceBatch.events(events)
            let context = try Self.context(events: batch.count)
            let ingest = device.ingest

            // Act
            let summary = try await device.write { txn throws(StoreFailure) in try ingest.applyToDevice(batch, context: context, in: &txn) }
            let after = try await CoreSnapshot.of(device)

            // Assert
            #expect(summary.discarded == 4)
            #expect(summary.roomKeys == 1)
            #expect(after.tables.inboundSessions == 1)
        }
    }

    /// A plaintext `m.room_key_request` event from this account's other device `OTHERDEVICE`.
    private static func keyRequest(id: String, action: String, from user: UserId) -> JSONValue {
        var content = JSONObject(members: [
            JSONObject.Member(key: "action", value: .string(action)), JSONObject.Member(key: "requesting_device_id", value: "OTHERDEVICE"),
            JSONObject.Member(key: "request_id", value: .string(id)),
        ])
        if action == "request" {
            content["body"] = [
                "algorithm": "m.megolm.v1.aes-sha2", "room_id": "!room:fabric.test", "session_id": .string("session-\(id)"),
                "sender_key": "c2VuZGVy",
            ]
        }
        return ["sender": user.jsonValue(), "type": "m.room_key_request", "content": .object(content)]
    }
}
