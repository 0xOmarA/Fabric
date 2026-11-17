import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// A forged copy that arrives first never blocks the creator's own key (EI 1.21; level L2: the sessions, the messages and
/// the Olm channel are vodozemac's bytes). A copy that nothing authenticated (a backup entry, a forward, an import) can be
/// written by the server: a session's ID and signing key are on every message, and the ratchet is anything it likes.
/// Before, such a copy held first made the creator's `m.room_key` "disjoint" and refused, so Bob's messages stayed
/// unreadable for good. Now the direct copy replaces it, and what the forged copy decrypted is decrypted again.
@Suite(.serialized, .scratchDirectory) struct DirectKeyReplacesForgedCopyInteropTests {
    /// A forged backup copy of Bob's session at index 0, then Bob's real key at index 0 over Olm: Bob's message, which the
    /// forged copy could not read, decrypts with his words, and the held copy is the direct one.
    @Test func forgedBackupCopyThenTheRealDirectKeyDecrypts() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let world = try await ForgedWorld.make(oracle)
            _ = try await world.deliver(try await world.forgedCopy(), as: .backup(try BackupVersion("1")))
            let refs = try await world.bobWrites("The real words")
            let before = try await world.device.read(refs[0])

            // Act
            let summary = try await world.device.applyToDevice([try await world.bob.event("m.room_key", world.group.roomKey(room: world.room))])

            // Assert
            if case .decrypted = before {
                Issue.record("the forged copy read Bob's message")
            }
            #expect(summary.roomKeys == 1)
            #expect(try await world.device.contents(of: refs[0])?.content.bytes == world.built[0].payload.contentBytes)
            #expect(try await world.held().capability == .direct)
        }
    }

    /// Bob's message decrypted with an unauthenticated copy, then a direct copy whose ratchet does not meet it: the direct
    /// copy replaces it, and the message is decrypted again with it. Here the direct ratchet is the made-up one, so the
    /// message can no longer be read: nothing the replaced copy gave it is kept.
    @Test func eventsTheReplacedCopyDecryptedAreDecryptedAgain() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let world = try await ForgedWorld.make(oracle)
            _ = try await world.deliver(try await world.group.inboundCopy(at: 0), as: .backup(try BackupVersion("1")))
            let refs = try await world.bobWrites("Read with the backup's copy")
            let before = try await world.device.contents(of: refs[0])

            // Act
            let summary = try await world.deliver(
                try await world.forgedCopy(), as: .direct(.pendingDevice(curve25519: world.bob.device.curve25519, claimedEd25519: world.bob.device.ed25519)))
            let after = try await world.device.read(refs[0])

            // Assert
            #expect(before?.content.bytes == world.built[0].payload.contentBytes)
            #expect(summary.improved == 1)
            if case .decrypted = after {
                Issue.record("the message kept what the replaced copy decrypted")
            }
            #expect(try await world.held().capability == .direct)
        }
    }

    /// The other way round changes nothing: Bob's direct copy is held from index 5, and a forged backup copy at the lower
    /// index 0, whose ratchet does not meet it, is refused; the held copy stays Bob's and his message at index 5 still
    /// decrypts.
    @Test func forgedCopyNeverReplacesTheDirectOne() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let world = try await ForgedWorld.make(oracle)
            _ = try await world.deliver(
                try await world.group.inboundCopy(at: 5),
                as: .direct(.pendingDevice(curve25519: world.bob.device.curve25519, claimedEd25519: world.bob.device.ed25519)))
            var refs: [EncryptedEventRef] = []
            for index in 0..<6 {
                refs += try await world.bobWrites("Message \(index)")
            }

            // Act
            let summary = try await world.deliver(try await world.forgedCopy(), as: .backup(try BackupVersion("1")))

            // Assert
            #expect(summary.rejected == 1)
            #expect(try await world.device.contents(of: refs[5])?.content.bytes == world.built[5].payload.contentBytes)
            let held = try await world.held()
            #expect(held.capability == .direct)
            #expect(held.state.firstKnownIndex == MessageIndex(5))
        }
    }
}

/// Alice's Mac, Bob's vodozemac device connected over Olm, and Bob's room session.
private final class ForgedWorld: Sendable {
    /// The Mac.
    let device: DecryptionDevice
    /// Bob's device.
    let bob: OlmKeySender
    /// Bob's room session.
    let group: VodozemacGroup
    /// The room.
    let room: RoomId
    /// Bob.
    let bobUser: UserId
    /// The oracle.
    let oracle: Vodozemac
    /// The messages Bob wrote.
    private let written = Mutex<[MegolmRoomEvent]>([])

    /// The messages Bob wrote, as built.
    var built: [MegolmRoomEvent] {
        written.withLock { $0 }
    }

    /// A world from its parts.
    private init(device: DecryptionDevice, bob: OlmKeySender, group: VodozemacGroup, oracle: Vodozemac) throws {
        room = try RoomId("!room:fabric.test")
        bobUser = try UserId("@bob:fabric.test")
        self.device = device
        self.bob = bob
        self.group = group
        self.oracle = oracle
    }

    /// A new world.
    static func make(_ oracle: Vodozemac) async throws -> ForgedWorld {
        let device = try await DecryptionDevice.create()
        let bob = try await OlmKeySender.connect(oracle, user: try UserId("@bob:fabric.test"), device: try DeviceId("BOBDEVICE"), to: device, oneTimeKey: 0)
        let group = try #require(try await VodozemacGroup.create(oracle, count: 1).first)
        return try ForgedWorld(device: device, bob: bob, group: group, oracle: oracle)
    }

    /// A copy of Bob's session as the server can write one: its ID and signing key, a made-up ratchet at index 0.
    func forgedCopy() async throws -> MegolmInboundState {
        let real = try await group.inboundCopy(at: 0)
        let parts = (0..<MegolmRatchet.length).map { _ in UInt8.random(in: 0...255) }
        return MegolmInboundState(
            signingKey: real.signingKey, ratchet: try MegolmRatchet(parts: SecretBytes(parts), index: MessageIndex(0)), origin: real.origin)
    }

    /// Delivers `state` as Bob's copy with `provenance`.
    func deliver(_ state: MegolmInboundState, as provenance: SessionProvenance) async throws -> DeliverySummary {
        let decryption = device.ingest.decryption
        let room = room
        let user = bobUser
        let curve = bob.device.curve25519
        let claimed = bob.device.ed25519
        return try await device.core.write { txn throws(StoreFailure) in
            let sender = InboundSender(curve: curve, user: try txn.intern(user), claimedEd25519: claimed)
            return try decryption.deliver(
                [InboundCopy(state: state, room: try txn.intern(room), sender: sender, provenance: provenance, sharedHistory: .shared)], in: &txn)
        }
    }

    /// Bob's next message, stored and decrypted.
    func bobWrites(_ body: String) async throws -> [EncryptedEventRef] {
        let count = built.count
        let made = try await MegolmEvents.encrypt(
            [MegolmEvents.Plan(group: group, id: try EventId("$b\(count):fabric.test"), sender: bobUser, payload: MegolmEvents.text(body, room: room))],
            with: oracle)
        written.withLock { $0 += made }
        let refs = try await device.store(made, in: room)
        _ = try await device.decrypt(refs, in: room)
        return refs
    }

    /// The held copy of Bob's session.
    func held() async throws -> StoredInboundSession {
        let id = try await group.inboundCopy(at: 0).sessionId
        return try await device.core.read { txn throws(StoreFailure) in
            guard case .found(let stored) = try InboundMegolmStore.session(id, in: txn) else {
                throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "session not held"))
            }
            return stored
        }
    }
}
