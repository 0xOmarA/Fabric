package import FabricCrypto
internal import FabricProtocol
package import FabricStore

/// Whether `e2ee.backupUpload` uploads now (EI 1.27): the one decision its chunks act on and the waits on its drain read
/// (`BackupProgressRows.uploadDrain(to:own:in:)`), so a wait for uploads never outlives a job that stopped uploading.
///
/// In order: no known version, the user's `disabled` preference (`m.key_backup` `enabled: false`) and a stored trust
/// `notApplicable` (the version must be read again, as after `M_WRONG_ROOM_KEYS_VERSION` or `M_NOT_FOUND`) pause uploads; a stored trust
/// that the inputs no longer give is rewritten first; a trust that does not allow uploads, or a public key that does not
/// decode, pauses them. A paused job changes no row, so only a change of the backup state (a version read, the
/// preference, the trust's inputs) starts it again.
///
/// ```swift
/// switch try BackupUploadStanding.of(try BackupStateStore.current(in: snapshot), own: device, in: snapshot) {
/// case .uploading(let version, let publicKey): upload(to: version, under: publicKey)
/// case .trustToRefresh(let trust): record(trust)
/// case .paused: drained()
/// }
/// ```
package enum BackupUploadStanding: Sendable {
    /// Uploads go to this version, encrypted for its public key.
    case uploading(KnownBackupVersion, Curve25519PublicKey)
    /// The stored trust is not the one its inputs give now: the next chunk records this one, then decides again.
    case trustToRefresh(BackupTrustCode)
    /// Nothing uploads until the backup state changes.
    case paused(BackupUploadPause)

    /// The standing of `state` for `own`'s account, the trust evaluated over `source`.
    package static func of<Source: ReadableTransaction & ~Copyable>(_ state: BackupState, own: OwnDevice, in source: borrowing Source)
        throws(StoreFailure) -> BackupUploadStanding
    {
        guard let version = state.known else {
            return .paused(.noVersion)
        }
        guard state.preference != .disabled else {
            return .paused(.disabledByPreference)
        }
        guard state.trust != .notApplicable else {
            return .paused(.versionToReadAgain)
        }
        let trust = try BackupTrustEvaluation.evaluate(version, own: own, in: source)
        guard trust.code == state.trust else {
            return .trustToRefresh(trust.code)
        }
        guard trust.code.allowsUpload, let publicKey = try? Curve25519PublicKey(base64: version.authData.publicKey) else {
            return .paused(.notTrusted)
        }
        return .uploading(version, publicKey)
    }
}

/// Why `e2ee.backupUpload` uploads nothing.
package enum BackupUploadPause: Sendable, Equatable {
    /// The store knows no backup version.
    case noVersion
    /// The user turned backup off (`backup_state.preference` `disabled`).
    case disabledByPreference
    /// The version must be read again before anything uploads (stored trust `notApplicable`, as after
    /// `M_WRONG_ROOM_KEYS_VERSION` or `M_NOT_FOUND`).
    case versionToReadAgain
    /// The version's trust does not allow uploads, or its public key does not decode.
    case notTrusted
}
