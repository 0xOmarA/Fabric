import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The decryption service on room events vodozemac 0.10 encrypted (EI 1.20, 1.21; level L2: every ciphertext
/// and session key is an independent implementation's bytes). DC's sync engine and pagination arrive in later
/// waves, so the batch's step 5 and the other paths are driven as DC drives them: one transaction per path with
/// the container room passed beside each event.
@Suite(.serialized, .scratchDirectory) struct DecryptionInteropTests {
    /// Attack R1-B15: a session committed by another transaction (here a backup fetch's delivery) between a
    /// segment's prepare snapshot and its transaction is looked up again inside the transaction, so the event
    /// decrypts in that batch instead of being recorded as undecryptable.
    @Test func keyImportedBetweenPrepareAndCommitDecryptsInBatch() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let room = try RoomId("!room:fabric.test")
            let bob = try UserId("@bob:fabric.test")
            let device = try await DecryptionDevice.create()
            let group = try #require(try await VodozemacGroup.create(oracle, count: 1).first)
            let built = try await MegolmEvents.encrypt(
                [MegolmEvents.Plan(group: group, id: try EventId("$e1:fabric.test"), sender: bob, payload: MegolmEvents.text("hello", room: room))],
                with: oracle)
            let refs = try await device.store(built, in: room)
            let prepared = try await device.ingest.decryption.preDecrypt(refs, room: room, readers: device.core.readers)
            let copy = try await group.inboundCopy(at: 0)
            let decryption = device.ingest.decryption
            let version = try BackupVersion("1")
            let sender = try await Self.creator(device, user: bob, curve: try Curve25519PrivateKey.generate().publicKey)

            // Act
            let delivery = try await device.core.write { txn throws(StoreFailure) in
                try decryption.deliver(
                    [
                        InboundCopy(
                            state: copy, room: try txn.intern(room), sender: sender, provenance: .backup(version),
                            sharedHistory: .notShared)
                    ], in: &txn)
            }
            let summary = try await device.decrypt(refs, in: room, prepared: prepared)

            // Assert
            let first = try #require(refs.first)
            #expect(prepared.result(for: first.nid)?.observation == .absent)
            #expect(delivery.stored == 1)
            #expect(summary.decrypted == 1)
            #expect(summary.undecryptable.isEmpty)
            let contents = try #require(try await device.contents(of: first))
            #expect(contents.type.rawValue == "m.room.message")
            #expect(contents.content.bytes == built[0].payload.contentBytes)
        }
    }

    /// C41 (part): an event delivered by sync, delivered again after a restart and fetched again by `/context` is
    /// decrypted once and never flagged; a different event that reuses its session index (a replay) is
    /// `duplicateIndex`, and the original stays decrypted.
    @Test func replayedEventShownOnceNeverFlagged() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let room = try RoomId("!room:fabric.test")
            let bob = try UserId("@bob:fabric.test")
            let device = try await DecryptionDevice.create()
            let group = try #require(try await VodozemacGroup.create(oracle, count: 1).first)
            let sender = try await OlmKeySender.connect(oracle, user: bob, device: try DeviceId("BOBDEVICE"), to: device, oneTimeKey: 0)
            _ = try await device.applyToDevice([try await sender.event("m.room_key", group.roomKey(room: room))])
            let built = try await MegolmEvents.encrypt(
                [MegolmEvents.Plan(group: group, id: try EventId("$original:fabric.test"), sender: bob, payload: MegolmEvents.text("once", room: room))],
                with: oracle)
            let replay = MegolmRoomEvent(id: try EventId("$replay:fabric.test"), sender: bob, payload: built[0].payload, content: built[0].content)
            let refs = try await device.store(built + [replay], in: room)
            let original = [refs[0]]

            // Act
            let sync = try await device.decrypt(original, in: room)
            let redelivered = try await device.decrypt(original, in: room, with: device.relaunchedIngest())
            let context = try await device.decrypt(original, in: room)
            let replayed = try await device.decrypt([refs[1]], in: room)

            // Assert
            #expect(sync.decrypted == 1)
            #expect(redelivered.alreadyDecrypted == 1)
            #expect(context.alreadyDecrypted == 1)
            #expect(replayed.undecryptable == [.duplicateIndex: 1])
            #expect(try await device.contents(of: refs[0])?.content.bytes == built[0].payload.contentBytes)
            guard case .undecryptable(let reason) = try await device.read(refs[1]) else {
                Issue.record("the replayed event is not undecryptable")
                return
            }
            #expect(reason == .duplicateIndex)
        }
    }

    /// C60, backup 10: a session restored from backup decrypts with the unauthenticated provenance `backup`;
    /// when its creator's direct `m.room_key` arrives over Olm and its ratchet connects, the provenance becomes
    /// `direct` with the device's evidence, and the already decrypted event reads as authenticated without being
    /// decrypted again.
    @Test func backupSessionUpgradesToAuthenticatedOnDirectKey() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let room = try RoomId("!room:fabric.test")
            let bob = try UserId("@bob:fabric.test")
            let device = try await DecryptionDevice.create()
            let group = try #require(try await VodozemacGroup.create(oracle, count: 1).first)
            let sender = try await OlmKeySender.connect(oracle, user: bob, device: try DeviceId("BOBDEVICE"), to: device, oneTimeKey: 0)
            let creator = InboundSender(
                curve: sender.device.curve25519, user: try await Self.userNid(device, bob), claimedEd25519: sender.device.ed25519)
            let copy = try await group.inboundCopy(at: 0)
            let decryption = device.ingest.decryption
            let version = try BackupVersion("7")
            _ = try await device.core.write { txn throws(StoreFailure) in
                try decryption.deliver(
                    [InboundCopy(state: copy, room: try txn.intern(room), sender: creator, provenance: .backup(version), sharedHistory: .shared)],
                    in: &txn)
            }
            let built = try await MegolmEvents.encrypt(
                [MegolmEvents.Plan(group: group, id: try EventId("$history:fabric.test"), sender: bob, payload: MegolmEvents.text("from backup", room: room))],
                with: oracle)
            let refs = try await device.store(built, in: room)
            _ = try await device.decrypt(refs, in: room)
            let before = try await Self.provenance(of: refs[0], in: device)
            let decryptionsBefore = device.ingest.decryption.meter.megolmDecryptions

            // Act
            let summary = try await device.applyToDevice([try await sender.event("m.room_key", group.roomKey(room: room))])

            // Assert
            #expect(before == .backup(version))
            #expect(summary.roomKeys == 1)
            #expect(
                try await Self.provenance(of: refs[0], in: device)
                    == .direct(.pendingDevice(curve25519: sender.device.curve25519, claimedEd25519: sender.device.ed25519)))
            #expect(device.ingest.decryption.meter.megolmDecryptions == decryptionsBefore)
            #expect(try await device.contents(of: refs[0])?.content.bytes == built[0].payload.contentBytes)
        }
    }

    /// Backup 10: a copy that starts later than the held one (a backup export at index 5 of a session held from
    /// index 0) or at the same index changes nothing: the ratchet, first index, capability and provenance stay
    /// those of the held direct copy (hydrogen-web#116).
    @Test func worseImportChangesNothing() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let room = try RoomId("!room:fabric.test")
            let bob = try UserId("@bob:fabric.test")
            let device = try await DecryptionDevice.create()
            let group = try #require(try await VodozemacGroup.create(oracle, count: 1).first)
            let sender = try await OlmKeySender.connect(oracle, user: bob, device: try DeviceId("BOBDEVICE"), to: device, oneTimeKey: 0)
            _ = try await device.applyToDevice([try await sender.event("m.room_key", group.roomKey(room: room))])
            let creator = InboundSender(
                curve: sender.device.curve25519, user: try await Self.userNid(device, bob), claimedEd25519: sender.device.ed25519)
            let later = try await group.inboundCopy(at: 5)
            let same = try await group.inboundCopy(at: 0)
            let decryption = device.ingest.decryption
            let id = later.sessionId
            let held = try await Self.inbound(id, in: device)
            let version = try BackupVersion("1")

            // Act
            let summary = try await device.core.write { txn throws(StoreFailure) in
                let room = try txn.intern(room)
                return try decryption.deliver(
                    [
                        InboundCopy(state: later, room: room, sender: creator, provenance: .backup(version), sharedHistory: .shared),
                        InboundCopy(state: same, room: room, sender: creator, provenance: .imported(.keyExport), sharedHistory: .shared),
                    ], in: &txn)
            }

            // Assert
            let after = try await Self.inbound(id, in: device)
            #expect(summary.unchanged == 2)
            #expect(after.firstIndex == 0)
            #expect(after.capability == .direct)
            #expect(after.provenance == held.provenance)
            #expect(after.rowVersion == held.rowVersion)
            #expect(after.sharedHistory == .notShared)
        }
    }

    /// The interned integer of `user` in `device`'s store.
    static func userNid(_ device: DecryptionDevice, _ user: UserId) async throws -> UserNid {
        try await device.core.write { txn throws(StoreFailure) in try txn.intern(user) }
    }

    /// A creating device of `user` with identity key `curve` and a fresh claimed signing key.
    static func creator(_ device: DecryptionDevice, user: UserId, curve: Curve25519PublicKey) async throws -> InboundSender {
        InboundSender(curve: curve, user: try await userNid(device, user), claimedEd25519: try Ed25519PrivateKey.generate().publicKey)
    }

    /// The provenance a reader shows for `event`.
    static func provenance(of event: EncryptedEventRef, in device: DecryptionDevice) async throws -> SessionProvenance? {
        guard case .decrypted(let decrypted) = try await device.read(event) else {
            return nil
        }
        return decrypted.provenance
    }

    /// The stored row of session `id`.
    static func inbound(_ id: FabricCrypto.MegolmSessionId, in device: DecryptionDevice) async throws -> InboundSummary {
        try await device.core.read { txn throws(StoreFailure) in
            guard case .found(let stored) = try InboundMegolmStore.session(id, in: txn) else {
                throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "session not held"))
            }
            return InboundSummary(
                firstIndex: stored.state.firstKnownIndex.value, capability: stored.capability,
                provenance: try SessionProvenance(stored: stored.provenance), sharedHistory: stored.sharedHistory,
                rowVersion: stored.rowVersion.value)
        }
    }
}

/// What a test compares of one stored inbound session.
struct InboundSummary: Sendable, Equatable {
    /// The first known index.
    let firstIndex: UInt32
    /// The provenance kind of the copy that gave it.
    let capability: SessionProvenanceKind
    /// The most authentic provenance.
    let provenance: SessionProvenance
    /// The shared-history flag.
    let sharedHistory: SharedHistory
    /// The row version.
    let rowVersion: Int64
}
