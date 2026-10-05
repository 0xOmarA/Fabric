internal import FabricCore
internal import FabricCrypto
internal import FabricStore

/// Who sent a decrypted room event, as far as the stored session and device rows establish it (EI 1.20).
///
/// The session's owner (`inbound_megolm.sender_user_nid`, set by the delivering channel) must be the event's
/// sender. When it is not, as with a bridge bot encrypting for its users, the event decrypts with the
/// `otherUsersDevice(owner)` binding only if the creating device is cross-signed by its owner; otherwise it is
/// `invalid(.senderMismatch)`. The recorded evidence is the creating device's row when one with the session's
/// identity and signing keys is stored, else the keys the session claimed, upgraded when the list arrives.
///
/// ```swift
/// switch try SenderVerdict.binding(of: stored.sender, eventSender: senderNid, in: txn) { ... }
/// ```
enum SenderVerdict {
    /// The binding of an event from `eventSender` decrypted with a session created by `sender`.
    static func binding(of sender: InboundSender, eventSender: UserNid, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> Result<SenderBinding, DecryptionInvalidity>
    {
        guard sender.user != eventSender else {
            return .success(.eventSender)
        }
        guard case .interned(let owner) = try txn.identifier(of: sender.user),
            let device = try creatingDevice(of: sender, in: txn),
            case .crossSigned = try DeviceCrossSigning.verdict(for: device, owner: owner, in: txn)
        else {
            return .failure(.senderMismatch)
        }
        return .success(.otherUsersDevice(owner))
    }

    /// The evidence of the device that created a session.
    static func evidence<Source: CryptoStateSource & ~Copyable>(of sender: InboundSender, in source: borrowing Source)
        throws(StoreFailure) -> SenderEvidence
    {
        guard let device = try creatingDevice(of: sender, in: source) else {
            return .pendingDevice(curve25519: sender.curve, claimedEd25519: sender.claimedEd25519)
        }
        return .device(device.id, curve25519: device.curve25519, ed25519: device.ed25519)
    }

    /// The stored device of the session's owner with the session's identity and claimed signing keys.
    private static func creatingDevice<Source: CryptoStateSource & ~Copyable>(of sender: InboundSender, in source: borrowing Source)
        throws(StoreFailure) -> StoredDevice?
    {
        try DeviceStore.devices(withCurve: sender.curve, in: source).first {
            $0.user == sender.user && $0.ed25519 == sender.claimedEd25519
        }
    }
}
