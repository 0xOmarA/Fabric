internal import FabricCore
internal import FabricCrypto
internal import FabricProtocol
internal import FabricStore

/// The checks a decrypted Olm payload passes before anything acts on it (EI 1.16 steps 3 and 4, spec lines
/// 1781 to 1842), and the resolution of the sending device.
///
/// The payload must name the event's sender and this account as recipient, carry this device's signing key
/// as `recipient_keys.ed25519` and a signing key of its own; `sender_device_keys`, when present, must be a
/// validly self-signed object of the sender whose keys are the claimed signing key and the session's identity
/// key. The sender is then the stored device of that user with the session's identity key, whose signing key
/// must be the claimed one; without a stored device the evidence is pending and the user's list is queried.
///
/// ```swift
/// switch OlmPayloadChecks.sender(of: payload, event: event, sessionKey: senderKey, own: own, in: txn) {
/// case .success(let resolution): ...
/// case .failure(let rejection): summary.discarded += 1
/// }
/// ```
enum OlmPayloadChecks {
    /// Checks `payload`, received over a session with `sessionKey` in an event from `sender`, and resolves the
    /// sending device.
    static func sender(
        of payload: OlmPayload, sender: UserId, sessionKey: Curve25519PublicKey, own: OwnDeviceKeys,
        in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> Result<SenderResolution, PayloadRejection> {
        guard payload.sender == sender else {
            return .failure(.senderMismatch)
        }
        guard payload.recipient == own.device.user else {
            return .failure(.recipientMismatch)
        }
        guard payload.recipientKeys[.ed25519] == own.ed25519.base64 else {
            return .failure(.recipientKeyMismatch)
        }
        guard let text = payload.keys[.ed25519], let claimed = try? Ed25519PublicKey(base64: text) else {
            return .failure(.senderKeyInvalid)
        }
        if let object = payload.senderDeviceKeys {
            guard case .success(let device) = DeviceKeysValidation.validate(object, listedAs: sender, device: object.deviceId),
                device.ed25519 == claimed, device.curve25519 == sessionKey
            else {
                return .failure(.senderDeviceKeysInvalid)
            }
        }
        guard case .interned(let nid) = try txn.lookup(sender) else {
            return .success(SenderResolution(evidence: .pendingDevice(curve25519: sessionKey, claimedEd25519: claimed), listNeeded: .query))
        }
        let stored = try DeviceStore.devices(withCurve: sessionKey, in: txn).filter { $0.user == nid }
        guard let device = stored.first else {
            return .success(SenderResolution(evidence: .pendingDevice(curve25519: sessionKey, claimedEd25519: claimed), listNeeded: .query))
        }
        guard device.ed25519 == claimed else {
            return .failure(.signingKeyMismatch)
        }
        return .success(
            SenderResolution(evidence: .device(device.id, curve25519: sessionKey, ed25519: claimed), listNeeded: .none))
    }
}

/// The resolved sender of a decrypted payload.
struct SenderResolution {
    /// The evidence.
    let evidence: SenderEvidence
    /// Whether the sender's list must be queried to upgrade a pending evidence.
    let listNeeded: ListNeed
}

/// Whether a sender's device list must be fetched.
enum ListNeed {
    /// The stored list names the device.
    case none
    /// No stored device matches: track the user and query the list.
    case query
}

/// Why a decrypted payload was refused.
enum PayloadRejection: Error, Equatable {
    /// `sender` is not the event's sender.
    case senderMismatch
    /// `recipient` is not this account.
    case recipientMismatch
    /// `recipient_keys.ed25519` is not this device's signing key.
    case recipientKeyMismatch
    /// `keys.ed25519` is missing or not a key.
    case senderKeyInvalid
    /// `sender_device_keys` is not a valid object of the sender with the claimed and session keys.
    case senderDeviceKeysInvalid
    /// The stored device with the session's identity key has another signing key.
    case signingKeyMismatch
}
