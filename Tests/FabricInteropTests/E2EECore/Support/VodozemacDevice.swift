import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol

/// A vodozemac account standing in for another user's device, with what Fabric needs to address it and what
/// it needs to send to Fabric: Olm-encrypted to-device events whose payloads follow the spec's layout.
struct VodozemacDevice: Sendable {
    /// The oracle.
    let oracle: Vodozemac
    /// The owner.
    let user: UserId
    /// The device ID.
    let device: DeviceId
    /// The account handle.
    let account: Int64
    /// The identity key.
    let curve25519: Curve25519PublicKey
    /// The signing key.
    let ed25519: Ed25519PublicKey
    /// Its published one-time keys.
    let oneTimeKeys: [Curve25519PublicKey]

    /// A new account of `user` with `oneTimeKeys` one-time keys.
    static func create(_ oracle: Vodozemac, user: UserId, device: DeviceId, oneTimeKeys: Int) async throws -> VodozemacDevice {
        let result = try await oracle.send("account_new", ["one_time_keys": .number(JSONNumber(oneTimeKeys))])
        return VodozemacDevice(
            oracle: oracle, user: user, device: device, account: try result.member("account").int64(),
            curve25519: try Curve25519PublicKey(base64: try result.member("identity_key").string()),
            ed25519: try Ed25519PublicKey(base64: try result.member("ed25519_key").string()),
            oneTimeKeys: try result.member("one_time_keys").elements().map { try Curve25519PublicKey(base64: try $0.string()) })
    }

    /// How Fabric addresses this device.
    var recipient: ToDeviceRecipient {
        ToDeviceRecipient(user: user, device: device, curve25519: curve25519, ed25519: ed25519)
    }

    /// An outbound session to Fabric's device from one of its published one-time keys.
    func session(to fabric: CoreKeys, oneTimeKey: Curve25519PublicKey) async throws -> Int64 {
        try await oracle.outbound(
            from: OracleAccount(handle: account, identityKey: curve25519, oneTimeKeys: oneTimeKeys), identity: fabric.curve25519,
            oneTimeKey: oneTimeKey
        ).handle()
    }

    /// A new Megolm session's ID and session key, as an `m.room_key` content for `room` carries them.
    func roomKey(room: RoomId) async throws -> JSONValue {
        let group = try await oracle.send("group_new", .object(JSONObject()))
        return [
            "algorithm": "m.megolm.v1.aes-sha2", "room_id": room.jsonValue(), "session_id": .string(try group.member("session_id").string()),
            "session_key": .string(try group.member("session_key").string()),
        ]
    }

    /// The to-device event that carries `type` with `content` to Fabric's device over `session`.
    func encryptedEvent(type: String, content: JSONValue, over session: Int64, to fabric: CoreKeys, of fabricUser: UserId)
        async throws -> JSONValue
    {
        let payload: JSONValue = [
            "type": .string(type), "content": content, "sender": user.jsonValue(), "sender_device": device.jsonValue(),
            "recipient": fabricUser.jsonValue(), "recipient_keys": ["ed25519": .string(fabric.ed25519.base64)],
            "keys": ["ed25519": .string(ed25519.base64)],
        ]
        let message = try await oracle.encrypt(session, payload.encoded())
        return [
            "sender": user.jsonValue(), "type": "m.room.encrypted",
            "content": [
                "algorithm": "m.olm.v1.curve25519-aes-sha2", "sender_key": .string(curve25519.base64),
                "ciphertext": [JSONKey(fabric.curve25519.base64): ["type": .number(JSONNumber(message.type.wire)), "body": .string(message.base64)]],
            ],
        ]
    }
}

/// To-device events as `CryptoIngest` receives them.
enum ToDeviceBatch {
    /// The decoded events of `values`, in order.
    static func events(_ values: [JSONValue]) throws -> [Decoded<ToDeviceEvent>] {
        try values.map { Decoded<ToDeviceEvent>.decode(from: try JSONDocument.parse($0.encoded()).root) }
    }
}
