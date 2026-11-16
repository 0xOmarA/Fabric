import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Forwarded room keys and late keys (EI 1.16, 1.20, 1.22; C60; attack R2-PERFORMANCE-11) with vodozemac 0.10 as
/// every other device: its `GroupSession` builds the sessions and room events, `export_at` the forwarded keys,
/// and its Olm `Session` encrypts the to-device events (level L2).
///
/// This device is cross-signed by the same identity as the other own device in both tests: an own device answers only a
/// verified device, so an unverified one opens no request and every forward would be one nobody asked for.
@Suite(.serialized, .scratchDirectory) struct ForwardedKeyInteropTests {
    /// C60 (vodozemac driver as another user): a forward from another user is ignored even though Fabric asked
    /// for that session, and a forward from this account's cross-signed device for a session nobody asked for is
    /// ignored too: the waiting event still says its key is being asked for. Only the forward that answers an
    /// outstanding request from an own cross-signed device is stored, with provenance `forwarded(by:)` naming that
    /// device, and decrypts the waiting event.
    @Test func unsolicitedForwardedKeyIgnored() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let room = try RoomId("!room:fabric.test")
            let bob = try UserId("@bob:fabric.test")
            let device = try await DecryptionDevice.create()
            let other = try await OwnOtherDevice.create(oracle, user: device.user, device: try DeviceId("OTHERDEVICE"))
            let identity = try CrossSigningIdentity.create(for: device.user)
            let mac = try await OwnOtherDevice.create(oracle, user: device.user, device: device.core.own.device)
            try await identity.install(
                [try other.deviceKeys(signedBy: identity.selfSigning), try mac.deviceKeys(signedBy: identity.selfSigning)], in: device)
            try await identity.markVerifiedHere(in: device)
            let groups = try await VodozemacGroup.create(oracle, count: 2)
            let requested = groups[0]
            let unrequested = groups[1]
            let built = try await MegolmEvents.encrypt(
                [MegolmEvents.Plan(group: requested, id: try EventId("$waiting:fabric.test"), sender: bob, payload: MegolmEvents.text("asked for", room: room))],
                with: oracle)
            let refs = try await device.store(built, in: room)
            let first = try await device.decrypt(refs, in: room)
            let mallory = try await OlmKeySender.connect(
                oracle, user: try UserId("@mallory:fabric.test"), device: try DeviceId("MALLORY"), to: device, oneTimeKey: 0)
            let own = try await OlmKeySender.connect(other.vodozemac, to: device, oneTimeKey: 1)
            let creator = try await VodozemacDevice.create(oracle, user: bob, device: try DeviceId("BOBDEVICE"), oneTimeKeys: 0)
            let fromMallory = try await mallory.event("m.forwarded_room_key", try await Self.forward(requested, room: room, creator: creator))
            let unsolicited = try await own.event("m.forwarded_room_key", try await Self.forward(unrequested, room: room, creator: creator))
            let answer = try await own.event("m.forwarded_room_key", try await Self.forward(requested, room: room, creator: creator))

            // Act
            let ignored = try await device.applyToDevice([fromMallory, unsolicited])
            let stateAfterIgnored = try await device.read(refs[0])
            let accepted = try await device.applyToDevice([answer])

            // Assert
            #expect(first.undecryptable == [.keyNotYetReceived: 1])
            #expect(ignored.decrypted == 2)
            #expect(ignored.forwardedKeys == 0)
            #expect(ignored.discarded == 2)
            guard case .undecryptable(.askingOtherDevices(.keyNotYetReceived)) = stateAfterIgnored else {
                Issue.record("the waiting event changed after ignored forwards: \(stateAfterIgnored)")
                return
            }
            #expect(try await Self.isHeld(unrequested, in: device) == false)
            #expect(accepted.forwardedKeys == 1)
            #expect(accepted.lateKeys.decrypted == 1)
            guard case .decrypted(let decrypted) = try await device.read(refs[0]) else {
                Issue.record("the answered forward did not decrypt the waiting event")
                return
            }
            #expect(
                decrypted.provenance
                    == .forwarded(by: .device(other.vodozemac.device, curve25519: other.vodozemac.curve25519, ed25519: other.vodozemac.ed25519)))
            #expect(try decrypted.payload.contents().content.bytes == built[0].payload.contentBytes)
        }
    }

    /// Attack R2-PERFORMANCE-11 (transaction-level variant): 400 forwarded keys answering 400 outstanding
    /// requests, each session with one waiting event, applied through `CryptoIngest.applyToDevice` in one
    /// transaction: exactly 200 waiting events decrypt inline, the 100 notify candidates among them first even
    /// though their keys come late in the batch, and the other 200 sessions are marked; `e2ee.redecrypt` then
    /// drains them in chunks of at most 100 until every event is decrypted. (The run through a real sync response
    /// with nio forwarding the keys is W6.1's.)
    @Test func fourHundredForwardedKeysDecryptAtMostTwoHundredInline() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let room = try RoomId("!room:fabric.test")
            let bob = try UserId("@bob:fabric.test")
            let device = try await DecryptionDevice.create()
            let other = try await OwnOtherDevice.create(oracle, user: device.user, device: try DeviceId("OTHERDEVICE"))
            let identity = try CrossSigningIdentity.create(for: device.user)
            let mac = try await OwnOtherDevice.create(oracle, user: device.user, device: device.core.own.device)
            try await identity.install(
                [try other.deviceKeys(signedBy: identity.selfSigning), try mac.deviceKeys(signedBy: identity.selfSigning)], in: device)
            try await identity.markVerifiedHere(in: device)
            let groups = try await VodozemacGroup.create(oracle, count: 400)
            let plans = try groups.enumerated().map { index, group in
                MegolmEvents.Plan(group: group, id: try EventId("$e\(index):fabric.test"), sender: bob, payload: MegolmEvents.text("m\(index)", room: room))
            }
            let built = try await MegolmEvents.encrypt(plans, with: oracle)
            let candidates = built.enumerated().filter { $0.offset % 4 == 3 }.map(\.element.id)
            device.relevance.mark(candidates)
            let refs = try await device.store(built, in: room)
            let waiting = try await device.decrypt(refs, in: room)
            let sender = try await OlmKeySender.connect(other.vodozemac, to: device, oneTimeKey: 0)
            let creator = try await VodozemacDevice.create(oracle, user: bob, device: try DeviceId("BOBDEVICE"), oneTimeKeys: 0)
            var forwards: [JSONValue] = []
            for group in groups {
                forwards.append(try await sender.event("m.forwarded_room_key", try await Self.forward(group, room: room, creator: creator)))
            }
            let job = RedecryptJob(decryption: device.ingest.decryption)

            // Act
            let summary = try await device.applyToDevice(forwards)
            let inline = try await Self.decryptedEvents(refs, in: device)
            let marked = try await device.core.read { txn throws(StoreFailure) in try RedecryptMarks.count(in: txn) }
            let chunks = try await Self.drain(job, in: device)

            // Assert
            #expect(waiting.undecryptable == [.keyNotYetReceived: 400])
            #expect(summary.forwardedKeys == 400)
            #expect(summary.lateKeys.attempted == 200)
            #expect(summary.lateKeys.decrypted == 200)
            #expect(inline.count == 200)
            #expect(Set(candidates).isSubset(of: Set(inline)))
            #expect(marked == 200)
            #expect(chunks == [100, 100])
            #expect(try await Self.decryptedEvents(refs, in: device).count == 400)
            #expect(try await device.core.read { txn throws(StoreFailure) in try RedecryptMarks.count(in: txn) } == 0)
        }
    }

    /// The `m.forwarded_room_key` content of `group`, exported at index 0, created by `creator`.
    static func forward(_ group: VodozemacGroup, room: RoomId, creator: VodozemacDevice) async throws -> JSONValue {
        [
            "algorithm": "m.megolm.v1.aes-sha2", "room_id": room.jsonValue(), "sender_key": .string(creator.curve25519.base64),
            "session_id": group.sessionId.jsonValue(), "session_key": .string(try await group.exported(at: 0)),
            "sender_claimed_ed25519_key": .string(creator.ed25519.base64), "forwarding_curve25519_key_chain": .array([]),
        ]
    }

    /// Whether the store holds `group`'s session.
    static func isHeld(_ group: VodozemacGroup, in device: DecryptionDevice) async throws -> Bool {
        let key = try Ed25519PublicKey(base64: group.sessionId.rawValue)
        return try await device.core.read { txn throws(StoreFailure) in
            switch try InboundMegolmStore.session(FabricCrypto.MegolmSessionId(signingKey: key), in: txn) {
            case .found: true
            case .confirmedAbsent: false
            }
        }
    }

    /// The IDs of the events among `refs` that read as decrypted.
    static func decryptedEvents(_ refs: [EncryptedEventRef], in device: DecryptionDevice) async throws -> [EventId] {
        try await device.core.read { snapshot throws(StoreFailure) in
            let reader = DecryptedPayloadReader()
            var decrypted: [EventId] = []
            for ref in refs {
                if case .decrypted = try reader.read(ref.nid, in: snapshot) {
                    decrypted.append(ref.id)
                }
            }
            return decrypted
        }
    }

    /// Runs `job`'s chunks until it reports no work; returns the events each chunk processed.
    static func drain(_ job: RedecryptJob, in device: DecryptionDevice) async throws -> [Int] {
        var processed: [Int] = []
        while case .chunk(let plan) = try await device.core.read({ snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }) {
            let output = try await job.compute(plan)
            switch try await device.core.write({ txn throws(StoreFailure) in try job.commit(output, in: &txn) }) {
            case .progressed(let count): processed.append(count)
            case .drained, .discardedStale: return processed
            }
        }
        return processed
    }
}
