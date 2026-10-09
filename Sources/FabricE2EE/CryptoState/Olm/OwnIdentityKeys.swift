internal import FabricCrypto

/// This device's identity keys as `/keys/query` lists them (unpadded Base64), read from the stored Olm account: what
/// re-authentication compares the server's listing with to prove the device kept its keys (EI 1.11 continuity check).
package struct OwnIdentityKeys: Sendable, Equatable {
    /// The Ed25519 signing key.
    package let ed25519: String
    /// The Curve25519 identity key.
    package let curve25519: String
}

extension StoredOlmAccount {
    /// The account's public identity keys.
    package var identityKeys: OwnIdentityKeys {
        OwnIdentityKeys(ed25519: secrets.signingKey.publicKey.base64, curve25519: secrets.identityKey.publicKey.base64)
    }
}
