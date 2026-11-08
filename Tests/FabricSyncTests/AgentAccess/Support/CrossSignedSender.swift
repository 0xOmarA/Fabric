import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync

extension SealedSender {
    /// Delivers a new session of `sender` in `room` to `harness`'s store from a device of theirs the store lists
    /// cross-signed by their self-signing key, as an applied `/keys/query` answer lists it: their identity pinned at first
    /// sight, so EI's trust graph reads every message the session decrypts as `crossSignedUnverifiedUser`, or, with
    /// `verified`, marked verified, so it reads them as `verified`.
    static func crossSignedDevice(of sender: UserId, in room: RoomId, verified: Bool, harness: SendHarness) async throws -> SealedSender {
        let secrets = try OlmAccountSecrets.generate()
        let device = try DeviceId("CROSSSIGNED")
        let master = try Ed25519PrivateKey.generate()
        let selfSigning = try Ed25519PrivateKey.generate()
        let answer = try DeviceKeysQueryResult(
            json: try JSONDocument.parse(
                try Self.keysAnswer(of: sender, device: device, secrets: secrets, master: master, selfSigning: selfSigning).encoded()
            ).root)
        try await harness.write { txn throws(StoreFailure) in
            let nid = try txn.intern(sender)
            _ = try TrackedUserStore.track(sender, nid: nid, in: &txn)
            _ = try TrackedUserStore.markDirty(sender, nid: nid, in: &txn)
            let batch = try TrackedUserStore.pendingQueries(limit: 250, in: txn).filter { $0.user == sender }
            _ = try DeviceQueryApplication.apply(answer, to: batch, validation: .at(ServerInstant(milliseconds: 1_000)), in: &txn)
            if verified {
                try IdentityPins.markVerified(sender, master: master.publicKey, in: &txn)
            }
        }
        let curve = secrets.identityKey.publicKey
        let signing = secrets.signingKey.publicKey
        return try await deliver(of: sender, in: room, from: .device(device, curve25519: curve, ed25519: signing), curve: curve, signing: signing, harness: harness)
    }

    /// The `m.room.encrypted` edit `id` from `sender` of their message `original`, its relation in the clear as the spec
    /// asks and its payload replacing the text with `body`, encrypted with the session at its first index.
    func edit(_ id: String, of original: EventId, body: String, from sender: UserId) throws -> UnreadEvent {
        let relation: JSONValue = ["rel_type": "m.replace", "event_id": .string(original.rawValue)]
        let content: JSONValue = [
            "msgtype": "m.text", "body": .string("* " + body), "m.new_content": ["msgtype": "m.text", "body": .string(body)], "m.relates_to": relation,
        ]
        let payload: JSONValue = ["type": "m.room.message", "content": content, "room_id": room.jsonValue()]
        let encryption = try Megolm.encrypt(session, payload.encoded())
        let sessionId = try FabricCore.MegolmSessionId(session.sessionId.value)
        let outer: JSONValue = [
            "algorithm": "m.megolm.v1.aes-sha2", "ciphertext": .string(encryption.message.base64), "session_id": .string(sessionId.rawValue),
            "m.relates_to": relation,
        ]
        return UnreadEvent(id: try EventId(id), sender: sender, type: "m.room.encrypted", stateKey: nil, content: String(decoding: outer.encoded(), as: UTF8.self))
    }

    /// A `/keys/query` answer listing `device` of `user` with `secrets`' keys, signed by itself and by `selfSigning`, and
    /// `user`'s master and self-signing keys, the second signed by the first.
    private static func keysAnswer(
        of user: UserId, device: DeviceId, secrets: OlmAccountSecrets, master: Ed25519PrivateKey, selfSigning: Ed25519PrivateKey
    ) throws -> JSONValue {
        let listed: JSONValue = [
            "user_id": .string(user.rawValue), "device_id": .string(device.rawValue), "algorithms": ["m.olm.v1.curve25519-aes-sha2", "m.megolm.v1.aes-sha2"],
            "keys": [
                JSONKey("curve25519:\(device.rawValue)"): .string(secrets.identityKey.publicKey.base64),
                JSONKey("ed25519:\(device.rawValue)"): .string(secrets.signingKey.publicKey.base64),
            ],
        ]
        let selfSigned = try signed(listed, by: user, keyId: "ed25519:\(device.rawValue)", with: secrets.signingKey)
        let deviceObject = try signed(selfSigned, by: user, keyId: "ed25519:\(selfSigning.publicKey.base64)", with: selfSigning)
        let masterObject: JSONValue = [
            "user_id": .string(user.rawValue), "usage": ["master"], "keys": [JSONKey("ed25519:\(master.publicKey.base64)"): .string(master.publicKey.base64)],
        ]
        let selfSigningObject = try signed(
            [
                "user_id": .string(user.rawValue), "usage": ["self_signing"],
                "keys": [JSONKey("ed25519:\(selfSigning.publicKey.base64)"): .string(selfSigning.publicKey.base64)],
            ], by: user, keyId: "ed25519:\(master.publicKey.base64)", with: master)
        return [
            "device_keys": [JSONKey(user.rawValue): [JSONKey(device.rawValue): deviceObject]], "master_keys": [JSONKey(user.rawValue): masterObject],
            "self_signing_keys": [JSONKey(user.rawValue): selfSigningObject], "user_signing_keys": [:],
        ]
    }

    /// `object` with one more signature, by `user`'s key `keyId`, over its canonical JSON, beside those it carries.
    private static func signed(_ object: JSONValue, by user: UserId, keyId: String, with key: Ed25519PrivateKey) throws -> JSONValue {
        guard case .object(var members) = object else {
            return object
        }
        let signature = try key.sign(try SignedPayload.canonicalBytes(received: nil, built: object))
        var byUser = JSONObject()
        if case .some(.object(let signatures)) = members["signatures"], case .some(.object(let existing)) = signatures[JSONKey(user.rawValue)] {
            byUser = existing
        }
        byUser[JSONKey(keyId)] = .string(signature.base64)
        var signatures = JSONObject()
        signatures[JSONKey(user.rawValue)] = .object(byUser)
        members["signatures"] = .object(signatures)
        return .object(members)
    }
}
