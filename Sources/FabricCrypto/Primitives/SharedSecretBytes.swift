internal import CryptoKit
internal import FabricCore

/// The unsafe island of BB 1.6 for X25519 output: CryptoKit's `SharedSecret` exposes its bytes only through
/// `withUnsafeBytes`, and Olm's triple Diffie-Hellman needs the raw outputs concatenated before HKDF.
///
/// Safety: the bytes are copied out inside the closure, so the buffer CryptoKit lends never outlives it.
extension SharedSecret {
    /// The agreement output as secret bytes; the buffer is copied once into zeroing storage.
    var secretBytes: SecretBytes {
        unsafe withUnsafeBytes { buffer in
            unsafe SecretBytes(Array(buffer))
        }
    }
}
