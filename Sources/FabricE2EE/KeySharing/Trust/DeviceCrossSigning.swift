internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

/// Whether a stored device is cross-signed by its owner's current self-signing key (EI 1.14, 1.20, 1.22, 1.23).
///
/// The rules of key sharing and decryption that need it: forwarded keys are accepted, requests sent and
/// answered only for own devices cross-signed by the current self-signing key (spec lines 1345 to 1350) under a
/// master key this Mac trusts (`OwnTrustedDevices` adds that), and an
/// event whose session belongs to another user decrypts with the bridge warning only if the creating device is
/// cross-signed by that user (spec lines 81 to 91). The check reads the stored self-signing key, which
/// `CrossSigningKeys` stored only after verifying the master key's signature over it, and verifies its signature
/// over the device's received `device_keys` object. Trust in the master key itself is the trust graph's (W7.3).
///
/// ```swift
/// guard case .crossSigned = try DeviceCrossSigning.verdict(for: device, owner: me, in: txn) else { return .refused }
/// ```
enum DeviceCrossSigning {
    /// Whether `device` of `owner` carries a valid signature by `owner`'s stored, valid self-signing key.
    static func verdict<Source: ReadableTransaction & ~Copyable>(
        for device: StoredDevice, owner: UserId, in source: borrowing Source
    ) throws(StoreFailure) -> CrossSigningVerdict {
        guard case .found(let key) = try CrossSigningKeys.key(.selfSigning, of: device.user, in: source), key.validity == .valid,
            let selfSigning = try? Ed25519PublicKey(validating: key.publicKey),
            let object = try? DeviceKeysObject(json: try JSONDocument.parse(device.signedJSON).root),
            let text = object.signatures.signature(by: owner, key: KeyID(algorithm: .ed25519, identifier: selfSigning.base64)),
            let signature = try? Ed25519Signature(base64: text), let covered = try? object.signedBytes(),
            case .valid = selfSigning.verifies(signature, over: covered)
        else {
            return .notCrossSigned
        }
        return .crossSigned
    }
}

/// Whether a device is cross-signed by its owner.
enum CrossSigningVerdict: Sendable, Equatable {
    /// Signed by the owner's current self-signing key.
    case crossSigned
    /// No valid signature by a valid self-signing key.
    case notCrossSigned
}
