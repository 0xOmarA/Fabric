internal import CryptoKit
package import FabricCore

/// X25519 agreement that refuses a non-contributory (all-zero) result, matching vodozemac (EI 1.3, C65).
///
/// `Curve25519PublicKey` already refuses the low-order points that produce an all-zero output; the output
/// check here is the second line, so no code path can feed an attacker-known secret into HKDF.
///
/// ```swift
/// let shared = try KeyAgreement.agree(identityKey, peerOneTimeKey)
/// ```
package enum KeyAgreement {
    /// Computes the shared secret; the bytes leave CryptoKit only in `SharedSecretBytes.swift` (island).
    package static func agree(_ ours: Curve25519PrivateKey, _ theirs: Curve25519PublicKey)
        throws(KeyAgreementError) -> SecretBytes
    {
        let shared: SecretBytes
        do {
            let peer = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: theirs.bytes)
            shared = try ours.cryptoKitKey().sharedSecretFromKeyAgreement(with: peer).secretBytes
        } catch {
            /* CryptoKit throws for an all-zero output and for wrong lengths, which validation excludes. */
            throw .nonContributory
        }
        guard ConstantTime.isAllZero(shared) == .nonZero else {
            throw .nonContributory
        }
        return shared
    }
}

/// Why an agreement produced no usable secret.
package enum KeyAgreementError: Error, Sendable, Equatable {
    /// The result is all zero: the peer's key carries no contribution an attacker could not predict.
    case nonContributory
}
