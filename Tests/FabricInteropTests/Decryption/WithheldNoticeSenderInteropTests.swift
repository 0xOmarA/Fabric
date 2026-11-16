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

/// Who may say a session's key is withheld (EI 1.20; level L2: the notices that arrive over Olm are vodozemac's bytes):
/// only the device that created the session, over its Olm channel. A notice in clear, from anyone (another member, the
/// server, the creator too), or one over another device's channel naming the creator's key, counts for nothing: the
/// creator's messages keep waiting for their key and the key is asked of this account's other devices. Before, the
/// notice was looked up by session alone, so any of them labelled Bob's messages withheld and stopped the request.
@Suite(.serialized, .scratchDirectory) struct WithheldNoticeSenderInteropTests {
    /// Mallory sends, in clear, a withheld notice naming Bob's session and Bob's device key. Bob's message that arrives
    /// next still waits for its key, and its key is asked of this account's other devices.
    @Test func aNoticeInClearFromAnotherMemberLabelsNothing() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let world = try await WithheldWorld.make(oracle)
            let notice = world.notice(from: world.mallory, naming: world.bob.device.curve25519)

            // Act
            let summary = try await world.device.applyToDevice([notice])
            let reason = try await world.bobWrites("After the notice")
            let request = try await world.request()

            // Assert
            #expect(summary.withheldNotices == 0)
            #expect(summary.discarded == 1)
            #expect(reason == .keyNotYetReceived)
            #expect(request)
        }
    }

    /// Bob's own device sends the same notice in clear: it is not authenticated either, so it counts for nothing.
    @Test func aNoticeInClearFromTheCreatorLabelsNothing() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let world = try await WithheldWorld.make(oracle)
            let notice = world.notice(from: world.bobUser, naming: world.bob.device.curve25519)

            // Act
            _ = try await world.device.applyToDevice([notice])
            let reason = try await world.bobWrites("After the notice")

            // Assert
            #expect(reason == .keyNotYetReceived)
            #expect(try await world.request())
        }
    }

    /// Mallory's device sends, over its own Olm channel, a notice that names Bob's device key: the channel is not Bob's,
    /// so the notice counts for nothing.
    @Test func aNoticeOverAnotherDevicesChannelLabelsNothing() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let world = try await WithheldWorld.make(oracle)
            let mallory = try await OlmKeySender.connect(
                oracle, user: world.mallory, device: try DeviceId("MALLORYDEVICE"), to: world.device, oneTimeKey: 1)
            let content = world.content(naming: world.bob.device.curve25519)

            // Act
            let summary = try await world.device.applyToDevice([try await mallory.event("m.room_key.withheld", content)])
            let reason = try await world.bobWrites("After the notice")

            // Assert
            #expect(summary.decrypted == 1)
            #expect(summary.withheldNotices == 0)
            #expect(reason == .keyNotYetReceived)
            #expect(try await world.request())
        }
    }

    /// Bob's device itself sends the notice over its Olm channel: Bob's message already waiting is labelled withheld with
    /// his code, and so is the one that arrives next.
    @Test func aNoticeOverTheCreatorsChannelLabelsTheCreatorsMessages() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let world = try await WithheldWorld.make(oracle)
            let waiting = try await world.bobWrites("Before the notice")
            let content = world.content(naming: world.bob.device.curve25519)

            // Act
            let summary = try await world.device.applyToDevice([try await world.bob.event("m.room_key.withheld", content)])
            let relabelled = try await world.reason(of: world.sent[0])
            let next = try await world.bobWrites("After the notice")

            // Assert
            #expect(waiting == .keyNotYetReceived)
            #expect(summary.withheldNotices == 1)
            #expect(relabelled == .withheld(.unverified))
            #expect(next == .withheld(.unverified))
        }
    }

    /// Bob's genuine notice is about Bob's messages: Carol's message under the same session ID (a forgery, or a clash)
    /// is not labelled by it.
    @Test func theCreatorsNoticeLabelsNoOtherSendersMessages() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let world = try await WithheldWorld.make(oracle)
            let content = world.content(naming: world.bob.device.curve25519)
            _ = try await world.device.applyToDevice([try await world.bob.event("m.room_key.withheld", content)])

            // Act
            let carols = try await world.writes("From Carol", as: try UserId("@carol:fabric.test"))

            // Assert
            #expect(carols == .keyNotYetReceived)
        }
    }
}

/// Alice's Mac, Bob's vodozemac device connected to it over Olm, and Bob's room session, none of whose keys the Mac
/// holds.
private final class WithheldWorld: Sendable {
    /// The Mac.
    let device: DecryptionDevice
    /// Bob's device, connected over Olm.
    let bob: OlmKeySender
    /// Bob.
    let bobUser: UserId
    /// Another member.
    let mallory: UserId
    /// Bob's room session.
    let group: VodozemacGroup
    /// The room.
    let room: RoomId
    /// The oracle.
    let oracle: Vodozemac
    /// Every message stored so far, in order.
    private let stored = Mutex<[EncryptedEventRef]>([])

    /// The messages stored so far.
    var sent: [EncryptedEventRef] {
        stored.withLock { $0 }
    }

    /// A world from its parts.
    private init(device: DecryptionDevice, bob: OlmKeySender, bobUser: UserId, group: VodozemacGroup, room: RoomId, oracle: Vodozemac) throws {
        self.device = device
        self.bob = bob
        self.bobUser = bobUser
        mallory = try UserId("@mallory:fabric.test")
        self.group = group
        self.room = room
        self.oracle = oracle
    }

    /// A new world.
    static func make(_ oracle: Vodozemac) async throws -> WithheldWorld {
        let device = try await DecryptionDevice.create()
        let bobUser = try UserId("@bob:fabric.test")
        let bob = try await OlmKeySender.connect(oracle, user: bobUser, device: try DeviceId("BOBDEVICE"), to: device, oneTimeKey: 0)
        let group = try #require(try await VodozemacGroup.create(oracle, count: 1).first)
        return try WithheldWorld(device: device, bob: bob, bobUser: bobUser, group: group, room: try RoomId("!room:fabric.test"), oracle: oracle)
    }

    /// The content of an `m.unverified` notice about Bob's session naming `senderKey`.
    func content(naming senderKey: Curve25519PublicKey) -> JSONValue {
        [
            "algorithm": "m.megolm.v1.aes-sha2", "room_id": room.jsonValue(), "session_id": group.sessionId.jsonValue(),
            "sender_key": .string(senderKey.base64), "code": "m.unverified",
        ]
    }

    /// The notice in clear, sent by `user`.
    func notice(from user: UserId, naming senderKey: Curve25519PublicKey) -> JSONValue {
        ["sender": user.jsonValue(), "type": "m.room_key.withheld", "content": content(naming: senderKey)]
    }

    /// Bob's next message in the session, stored and decrypted; its reason.
    func bobWrites(_ body: String) async throws -> UndecryptableReason? {
        try await writes(body, as: bobUser)
    }

    /// `sender`'s next message in the session, stored and decrypted; its reason.
    func writes(_ body: String, as sender: UserId) async throws -> UndecryptableReason? {
        let count = sent.count
        let built = try await MegolmEvents.encrypt(
            [MegolmEvents.Plan(group: group, id: try EventId("$m\(count):fabric.test"), sender: sender, payload: MegolmEvents.text(body, room: room))],
            with: oracle)
        let refs = try await device.store(built, in: room)
        stored.withLock { $0 += refs }
        _ = try await device.decrypt(refs, in: room)
        return try await reason(of: refs[0])
    }

    /// The reason `event` cannot be read, nil when it can.
    func reason(of event: EncryptedEventRef) async throws -> UndecryptableReason? {
        guard case .undecryptable(let reason) = try await device.read(event) else {
            return nil
        }
        return reason
    }

    /// Whether a key request for Bob's session is open.
    func request() async throws -> Bool {
        let session = group.sessionId
        return try await device.core.read { txn throws(StoreFailure) in
            if case .found = try KeyRequestStore.request(for: session, in: txn) { true } else { false }
        }
    }
}
