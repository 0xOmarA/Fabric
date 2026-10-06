/// Whether Fabric may upload to the current backup version (EI 1.27, backup report mode 6).
///
/// Evaluated by `BackupTrustEvaluation` from the version's `auth_data` and the keys and devices this device
/// holds; signatures from unknown or deleted devices are ignored rather than counted as invalid, so a version
/// is never distrusted because an old device signed it.
///
/// ```swift
/// switch try BackupTrustEvaluation.evaluate(state.version, own: own, in: snapshot) {
/// case .signedByMaster, .signedByVerifiedOwnDevice, .keyMatchesTrustedKey: upload()
/// case .untrusted, .notApplicable: wait()
/// }
/// ```
package enum BackupTrust: Sendable, Equatable {
    /// Signed by our trusted master key.
    case signedByMaster
    /// Signed by an own device cross-signed by our current self-signing key.
    case signedByVerifiedOwnDevice
    /// Its public key matches a backup private key obtained from a trusted source.
    case keyMatchesTrustedKey(KeySource)
    /// None of the above.
    case untrusted(BackupDistrust)
    /// No version, or not read yet.
    case notApplicable

    /// The persisted code of the case.
    package var code: BackupTrustCode {
        switch self {
        case .signedByMaster: .signedByMaster
        case .signedByVerifiedOwnDevice: .signedByVerifiedOwnDevice
        case .keyMatchesTrustedKey: .keyMatchesTrustedKey
        case .untrusted: .untrusted
        case .notApplicable: .notApplicable
        }
    }
}

/// Why a backup version is not trusted (EI 1.27).
package enum BackupDistrust: Sendable, Equatable {
    /// The version uses an algorithm other than `m.megolm_backup.v1.curve25519-aes-sha2`.
    case unsupportedAlgorithm
    /// The `auth_data` has no valid Curve25519 `public_key`.
    case malformedAuthData
    /// No valid signature by a trusted key, and no held private key that derives its public key.
    case noTrustedSignatureOrKey
}
