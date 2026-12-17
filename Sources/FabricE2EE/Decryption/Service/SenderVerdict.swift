internal import FabricCore
internal import FabricCrypto
internal import FabricStore

/// Who sent a decrypted room event, as far as the stored session and device rows establish it (EI 1.20).
///
/// The session's owner must match the event sender. The device row supplies the evidence when its keys
/// match the session. Otherwise the record keeps the session's keys until the device list arrives.
///
///
/// ```swift
/// switch try SenderVerdict.binding(of: stored.sender, eventSender: senderNid) { ... }
/// ```
enum SenderVerdict {
    /// The binding of an event from `eventSender` decrypted with a session created by `sender`.
    static func binding(of sender: InboundSender, eventSender: UserNid) -> Result<SenderBinding, DecryptionInvalidity> {
        sender.user == eventSender ? .success(.eventSender) : .failure(.senderMismatch)
    }

    /// The evidence of the device that created a session.
    static func evidence<Source: ReadableTransaction & ~Copyable>(of sender: InboundSender, in source: borrowing Source)
        throws(StoreFailure) -> SenderEvidence
    {
        guard let device = try creatingDevice(of: sender, in: source) else {
            return .pendingDevice(curve25519: sender.curve, claimedEd25519: sender.claimedEd25519)
        }
        return .device(device.id, curve25519: device.curve25519, ed25519: device.ed25519)
    }

    /// The stored device of the session's owner with the session's identity and claimed signing keys.
    private static func creatingDevice<Source: ReadableTransaction & ~Copyable>(of sender: InboundSender, in source: borrowing Source)
        throws(StoreFailure) -> StoredDevice?
    {
        try DeviceStore.devices(withCurve: sender.curve, in: source).first {
            $0.user == sender.user && $0.ed25519 == sender.claimedEd25519
        }
    }
}
