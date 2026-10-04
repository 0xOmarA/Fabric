internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricStore
internal import os

/// The Olm half of freezing a to-device request (EI 1.15, E2): one encryption per recipient with its most
/// recently used session, every successor stored and the custody watermark advanced in the caller's
/// transaction, and the complete `{"messages": ...}` body built from the results.
///
/// ```swift
/// switch try ToDeviceEncryption.freeze(type: type, content: content, trace: trace, recipients: devices, from: own, in: &txn) {
/// case .frozen(let request): ...
/// case .nothingToSend: ...      // no recipient had a session
/// case .accountMissing: ...     // a store without an Olm account
/// }
/// ```
enum ToDeviceEncryption {
    /// Encrypts `type` with `content` for every recipient that has a session and freezes the request.
    static func freeze(
        type: EventType, content: JSONValue, trace: TraceID, recipients: [ToDeviceRecipient], from device: OwnDevice,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> ToDeviceFreezing {
        guard case .found(let account) = try OlmAccountStore.account(in: txn) else {
            Log.crypto.fault("to-device encryption without an Olm account")
            return .accountMissing
        }
        let own = try OwnDeviceKeys(device: device, account: account)
        var users: [UserId: JSONObject] = [:]
        var order: [UserId] = []
        var watermark: CustodyWatermark?
        var skipped = 0
        for recipient in recipients {
            let plaintext = OlmEnvelope.payload(type: type, content: content, trace: trace, from: own, to: recipient)
            switch try OlmSessionManager.encrypt(plaintext, to: recipient.curve25519, in: &txn) {
            case .encrypted(let outbound):
                if users[recipient.user] == nil {
                    order.append(recipient.user)
                }
                users[recipient.user, default: JSONObject()][JSONKey(recipient.device.rawValue)] =
                    OlmEnvelope.content(from: own.curve25519, to: recipient.curve25519, message: outbound.message)
                watermark = max(watermark ?? outbound.watermark, outbound.watermark)
            case .noSession, .failed:
                skipped += 1
            }
        }
        if skipped > 0 {
            Log.crypto.notice("to-device \(type.rawValue, privacy: .public): \(skipped, privacy: .public) recipients without an Olm session left out")
        }
        guard let watermark else {
            return .nothingToSend
        }
        let members = order.map { JSONObject.Member(key: JSONKey($0.rawValue), value: .object(users[$0] ?? JSONObject())) }
        return .frozen(
            FrozenToDevice(
                eventType: try encryptedType(), transaction: TransactionId.generate(),
                body: ["messages": .object(JSONObject(members: members))], output: .committed(watermark)))
    }

    /// `m.room.encrypted`.
    private static func encryptedType() throws(StoreFailure) -> EventType {
        do {
            return try EventType(OlmEnvelope.encryptedType)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "m.room.encrypted is not an event type"))
        }
    }
}

/// What freezing an encrypted to-device request produced.
enum ToDeviceFreezing {
    /// The request.
    case frozen(FrozenToDevice)
    /// No recipient had a session: nothing to send.
    case nothingToSend
    /// The store holds no Olm account.
    case accountMissing
}
