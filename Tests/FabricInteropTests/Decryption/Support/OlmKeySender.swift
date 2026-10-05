import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore

/// A vodozemac device with an Olm session to a Fabric device, sending it to-device events (room keys,
/// forwards, withheld notices) as Olm messages vodozemac encrypted.
struct OlmKeySender: Sendable {
    /// The sending device.
    let device: VodozemacDevice
    /// Its outbound Olm session to Fabric.
    let session: Int64
    /// Fabric's device keys.
    let fabric: CoreKeys
    /// Fabric's user.
    let fabricUser: UserId

    /// Connects `device` to `target` over the target's published one-time key number `oneTimeKey`.
    static func connect(_ device: VodozemacDevice, to target: DecryptionDevice, oneTimeKey: Int) async throws -> OlmKeySender {
        let fabric = try await target.core.keys()
        let keys = try await target.core.read { txn throws(StoreFailure) in try PreKeyStore.keys(.oneTime, state: .published, in: txn) }
        guard keys.indices.contains(oneTimeKey) else {
            throw OlmKeySenderError.noOneTimeKey(oneTimeKey)
        }
        return OlmKeySender(
            device: device, session: try await device.session(to: fabric, oneTimeKey: keys[oneTimeKey].publicKey), fabric: fabric,
            fabricUser: target.user)
    }

    /// A vodozemac device of `user` connected to `target`.
    static func connect(
        _ oracle: Vodozemac, user: UserId, device: DeviceId, to target: DecryptionDevice, oneTimeKey: Int
    ) async throws -> OlmKeySender {
        try await connect(
            try await VodozemacDevice.create(oracle, user: user, device: device, oneTimeKeys: 0), to: target, oneTimeKey: oneTimeKey)
    }

    /// The to-device event carrying `type` with `content` over the session.
    func event(_ type: String, _ content: JSONValue) async throws -> JSONValue {
        try await device.encryptedEvent(type: type, content: content, over: session, to: fabric, of: fabricUser)
    }
}

/// Why connecting failed.
enum OlmKeySenderError: Error {
    /// The Fabric device has no published one-time key with this number.
    case noOneTimeKey(Int)
}
