import FabricAPI
import FabricCore
import FabricCrypto
import FabricJSON
import FabricTestServer
import Testing

/// Bob's side of a SAS flow with Alice's peer, played by hand, so a test can send Alice an honest message or a tampered
/// one and read what her peer does with it. Each of Bob's messages is built from the spec ("Short Authentication String
/// (SAS) verification", "MAC calculation") with FabricCrypto's `Sas`; Bob's peer only carries it (`sendToDevice`) and
/// never syncs, so his own verification code never runs. Alice's messages are read from the server's request log.
struct HandPlayedSas {
    /// Alice, Bob and their server.
    let world: PeerWorld
    /// The flow's `transaction_id`.
    let id: String
    /// Bob's ephemeral key of the flow.
    let ephemeral: Curve25519PrivateKey

    /// Alice requests verification of Bob's device, Bob's hand answers `ready` offering `methods`, and Alice's sync reads
    /// the answer.
    static func requested(in world: PeerWorld, offering methods: [String] = ["m.sas.v1"]) async throws -> HandPlayedSas {
        let id = try await world.alice.requestVerification(of: world.bob.userId, device: world.bobAccount.deviceId, at: world.server.now)
        let hand = HandPlayedSas(world: world, id: id, ephemeral: try Curve25519PrivateKey.generate())
        try await hand.send(
            "ready", [ModelMember("from_device", .string(world.bobAccount.deviceId.rawValue)), ModelMember("methods", .array(methods.map { .string($0) }))])
        try await world.alice.sync()
        return hand
    }

    /// `requested(in:)`, and then Alice starts SAS.
    static func started(in world: PeerWorld) async throws -> HandPlayedSas {
        let hand = try await requested(in: world)
        try await world.alice.startSas(hand.id)
        return hand
    }

    /// Bob's hand accepts Alice's start with the v2 MAC unless `macMethod` names another, committing to the key
    /// `commitment` names over the canonical JSON of her start as it went out.
    func accept(committing commitment: HandCommitment, macMethod: String = "hkdf-hmac-sha256.v2") async throws {
        let canonical = try CanonicalJSON.encode(try alices("start"))
        let committed =
            switch commitment {
            case .toBobsKey: ephemeral.publicKey
            case .toAnotherKey: try Curve25519PrivateKey.generate().publicKey
            }
        try await send(
            "accept",
            [
                ModelMember("method", "m.sas.v1"), ModelMember("key_agreement_protocol", "curve25519-hkdf-sha256"), ModelMember("hash", "sha256"),
                ModelMember("message_authentication_code", .string(macMethod)), ModelMember("short_authentication_string", ["decimal", "emoji"]),
                ModelMember("commitment", .string(Sas.commitment(publicKey: committed, canonicalStartContent: canonical))),
            ])
    }

    /// Bob's hand accepts Alice's start committing as `commitment` says, Alice's sync sends her key, and Bob's hand
    /// sends his: the session of the two keys, before Alice's sync reads Bob's key.
    func exchangeKeys(committing commitment: HandCommitment) async throws -> HandPlayedSasSession {
        try await accept(committing: commitment)
        try await world.alice.sync()
        guard let aliceKey = try alices("key").field("key")?.textValue else {
            throw HandPlayedSasFailure.noKey
        }
        try await send("key", [ModelMember("key", .string(ephemeral.publicKey.base64))])
        return HandPlayedSasSession(hand: self, secret: try Sas.establish(ephemeral, try Curve25519PublicKey(base64: aliceKey)))
    }

    /// Sends Bob's `m.key.verification.<kind>` with `members` and the flow's `transaction_id` to Alice's device.
    func send(_ kind: String, _ members: [ModelMember]) async throws {
        try await world.bob.sendToDevice(
            type: "m.key.verification." + kind, content: .members(members + [ModelMember("transaction_id", .string(id))]),
            to: world.alice.userId, device: world.aliceAccount.deviceId)
    }

    /// The content of Alice's last `m.key.verification.<kind>` to Bob's device, as the request log holds it.
    func alices(_ kind: String) throws -> JSONValue {
        let sent = world.server.exchanges(
            matching: RequestPattern(
                .put, pathPrefix: "/_matrix/client/v3/sendToDevice/m.key.verification.\(kind)/",
                caller: .only(.bearer(world.aliceAccount.accessToken))))
        guard let last = sent.last else {
            throw HandPlayedSasFailure.noMessage(kind)
        }
        return try InProcessPeerTests.toDeviceContent(in: last.request, for: world.bobAccount)
    }

    /// How many `m.key.verification.<kind>` Alice sent Bob's device.
    func alicesCount(of kind: String) -> Int {
        world.server.count(
            matching: RequestPattern(
                .put, pathPrefix: "/_matrix/client/v3/sendToDevice/m.key.verification.\(kind)/",
                caller: .only(.bearer(world.aliceAccount.accessToken))))
    }
}

/// A hand-played flow whose two ephemeral keys are known.
struct HandPlayedSasSession {
    /// The flow.
    let hand: HandPlayedSas
    /// The shared secret of Bob's ephemeral key and Alice's.
    let secret: SasSharedSecret

    /// Bob's MAC goes to Alice as `form` builds it, before or after Alice's user confirms as `arrival` says, and Alice's
    /// peer has read it once this returns.
    func deliverMac(_ form: HandMac, arriving arrival: MacArrival) async throws {
        let alice = hand.world.alice
        switch arrival {
        case .beforeTheConfirm:
            try await sendMac(form)
            try await alice.sync()
            try await alice.confirmSas(hand.id)
        case .afterTheConfirm:
            try await alice.confirmSas(hand.id)
            try await sendMac(form)
            try await alice.sync()
        }
    }

    /// Sends Bob's `m.key.verification.mac` as `form` builds it: the v2 MAC (spec "MAC calculation") of Bob's device key
    /// and master key (Bob published one) and of their key IDs, or a tampered copy.
    func sendMac(_ form: HandMac) async throws {
        let world = hand.world
        guard let masterKey = await world.bob.masterKey else {
            throw HandPlayedSasFailure.noMasterKey
        }
        let context = SasMacContext(
            senderUser: world.bob.userId, senderDevice: world.bobAccount.deviceId, receiverUser: world.alice.userId,
            receiverDevice: world.aliceAccount.deviceId, flowId: hand.id)
        let deviceId = "ed25519:" + world.bobAccount.deviceId.rawValue
        let deviceKey = world.bob.signingKey
        let masterId = "ed25519:" + masterKey
        let mac = { (keyId: String, key: String) in
            ModelMember(keyId, .string(Sas.mac(secret, method: .hkdfHmacSha256V2, context: context, keyId: keyId, key: key)))
        }
        let macs: [ModelMember]
        let listed: [String]
        switch form {
        case .honest:
            macs = [mac(deviceId, deviceKey), mac(masterId, masterKey)]
            listed = [deviceId, masterId]
        case .keyListWithoutTheMasterKey:
            macs = [mac(deviceId, deviceKey), mac(masterId, masterKey)]
            listed = [deviceId]
        case .withoutTheDeviceKey:
            macs = [mac(masterId, masterKey)]
            listed = [masterId]
        case .deviceKeyMacOverTheMasterKey:
            macs = [mac(deviceId, masterKey), mac(masterId, masterKey)]
            listed = [deviceId, masterId]
        case .deviceKeyTwice:
            macs = [mac(deviceId, deviceKey), mac(deviceId, deviceKey), mac(masterId, masterKey)]
            listed = [deviceId, deviceId, masterId]
        }
        let keys = Sas.keyListMac(secret, method: .hkdfHmacSha256V2, context: context, keyIds: listed)
        try await hand.send("mac", [ModelMember("keys", .string(keys)), ModelMember("mac", .members(macs))])
    }
}

/// The key Bob's hand commits to in its accept.
enum HandCommitment: Sendable {
    /// Bob's ephemeral key, which his key message sends: the honest commitment.
    case toBobsKey
    /// Another key than the one Bob's key message sends.
    case toAnotherKey
}

/// How Bob's hand builds his MAC message.
enum HandMac: Sendable, CaseIterable, CustomTestStringConvertible {
    /// The MACs of his device key and master key, and of their two key IDs.
    case honest
    /// Both MACs, and a key-list MAC of the device key's ID alone.
    case keyListWithoutTheMasterKey
    /// The master key's MAC alone, with its right key-list MAC.
    case withoutTheDeviceKey
    /// The device key's ID with a MAC over the master key's value, the master key's MAC and the right key-list MAC.
    case deviceKeyMacOverTheMasterKey
    /// The device key's ID twice, each with its right MAC, the master key's MAC and the key-list MAC of all three IDs.
    case deviceKeyTwice

    /// Every form but the honest one.
    static let tampered: [HandMac] = allCases.filter { $0 != .honest }

    /// The case's name in the test report.
    var testDescription: String {
        "\(self)"
    }
}

/// When Bob's MAC reaches Alice's peer.
enum MacArrival: Sendable, CaseIterable, CustomTestStringConvertible {
    /// Alice's sync reads it while her codes are still shown; her confirm checks it.
    case beforeTheConfirm
    /// Alice's user confirms first; her sync reads it after her MAC is out.
    case afterTheConfirm

    /// The case's name in the test report.
    var testDescription: String {
        "\(self)"
    }
}

/// Why a hand-played flow could not go on.
enum HandPlayedSasFailure: Error {
    /// Alice sent no message of this kind to Bob.
    case noMessage(String)
    /// Alice's key message carried no key.
    case noKey
    /// Bob published no master key to MAC.
    case noMasterKey
}
