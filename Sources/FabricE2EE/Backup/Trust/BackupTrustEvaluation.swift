internal import FabricCore
internal import FabricCrypto
internal import FabricProtocol
package import FabricStore

/// The one trust function of key backup (EI 1.27): a pure read over the version's `auth_data` and the keys and
/// devices this device holds, evaluated wherever trust matters (the version read, the upload job, the
/// configuration verdict), so a change to any input shows at the next evaluation.
///
/// In order: a valid signature by the own master key this device trusts (`TrustGraph.ownMaster`); a valid
/// signature by an own device this Mac trusts (`OwnTrustedDevices`: listed, with its first keys, cross-signed under
/// a master key this Mac holds or verified); a held backup private key whose public half is the version's `public_key` (every source
/// of a held key is trusted, because each was checked against the published key or generated here). A
/// signature by a device this store does not hold, or by a deleted or uncross-signed one, is ignored, not
/// counted against the version.
///
/// ```swift
/// let trust = try BackupTrustEvaluation.evaluate(state.version, own: own, in: snapshot)
/// ```
package enum BackupTrustEvaluation {
    /// The algorithm Fabric reads and writes.
    package static let algorithm = "m.megolm_backup.v1.curve25519-aes-sha2"

    /// The trust of `knowledge` for `own`'s account.
    package static func evaluate<Source: TrustSource & ~Copyable>(
        _ knowledge: BackupVersionKnowledge, own: OwnDevice, in source: borrowing Source
    ) throws(StoreFailure) -> BackupTrust {
        guard case .known(let version) = knowledge else {
            return .notApplicable
        }
        return try evaluate(version, own: own, in: source)
    }

    /// The trust of a known version.
    package static func evaluate<Source: TrustSource & ~Copyable>(
        _ version: KnownBackupVersion, own: OwnDevice, in source: borrowing Source
    ) throws(StoreFailure) -> BackupTrust {
        guard let publicKey = try? Curve25519PublicKey(base64: version.authData.publicKey) else {
            return .untrusted(.malformedAuthData)
        }
        if let covered = try? version.authData.signedBytes(), let signatures = version.authData.signatures {
            if try signedByMaster(signatures, covered: covered, own: own, in: source) {
                return .signedByMaster
            }
            if try signedByTrustedDevice(signatures, covered: covered, own: own, in: source) {
                return .signedByVerifiedOwnDevice
            }
        }
        if case .found(let held) = try PrivateKeyStore.key(.backupDecryption, in: source), held.publicKey == publicKey.bytes {
            return .keyMatchesTrustedKey(held.source)
        }
        return .untrusted(.noTrustedSignatureOrKey)
    }

    /// The trust of a version whose algorithm is `algorithm`: any other algorithm is never trusted.
    package static func evaluate<Source: TrustSource & ~Copyable>(
        _ version: KnownBackupVersion, algorithm name: String, own: OwnDevice, in source: borrowing Source
    ) throws(StoreFailure) -> BackupTrust {
        guard name == algorithm else {
            return .untrusted(.unsupportedAlgorithm)
        }
        return try evaluate(version, own: own, in: source)
    }

    /// Whether the own master key this device trusts signed the `auth_data`.
    private static func signedByMaster<Source: TrustSource & ~Copyable>(
        _ signatures: Signatures, covered: [UInt8], own: OwnDevice, in source: borrowing Source
    ) throws(StoreFailure) -> Bool {
        guard case .trusted(let master) = try TrustGraph.ownMaster(of: own, in: source),
            let text = signatures.signature(by: own.user, key: KeyID(algorithm: .ed25519, identifier: master.base64))
        else {
            return false
        }
        return verifies(text, by: master, over: covered)
    }

    /// Whether an own device this Mac trusts signed the `auth_data`.
    private static func signedByTrustedDevice<Source: TrustSource & ~Copyable>(
        _ signatures: Signatures, covered: [UInt8], own: OwnDevice, in source: borrowing Source
    ) throws(StoreFailure) -> Bool {
        guard case .interned(let user) = try source.lookup(own.user),
            let signer = signatures.signers.first(where: { $0.userId == own.user })
        else {
            return false
        }
        for entry in signer.signatures.entries where entry.id.algorithm == .ed25519 {
            guard let id = try? DeviceId(entry.id.identifier), case .found(let device) = try DeviceStore.device(id, of: user, in: source),
                case .trusted = try OwnTrustedDevices.standing(of: device, owner: own, in: source)
            else {
                continue
            }
            if verifies(entry.value, by: device.ed25519, over: covered) {
                return true
            }
        }
        return false
    }

    /// Whether the Base64 signature `text` by `key` verifies over `covered`.
    private static func verifies(_ text: String, by key: Ed25519PublicKey, over covered: [UInt8]) -> Bool {
        guard let signature = try? Ed25519Signature(base64: text), case .valid = key.verifies(signature, over: covered) else {
            return false
        }
        return true
    }
}
