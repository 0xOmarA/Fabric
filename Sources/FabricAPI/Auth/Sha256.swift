internal import FabricCrypto

/// SHA-256 for the PKCE S256 code challenge and the identity server's lookup hashes, computed by CryptoKit through
/// FabricCrypto's `SHA256Digest`.
///
/// FabricAPI depends on FabricCrypto (backbone 1.1), so the digest comes from the system's cryptography rather than
/// an implementation of its own. The unit tests check it against the RFC 7636 appendix B vector, against Python's
/// `hashlib` for verifiers of every legal length, and against the spec's lookup-hash vectors.
enum Sha256 {
    /// The 32-byte digest of `message`.
    static func hash(_ message: [UInt8]) -> [UInt8] {
        SHA256Digest.hash(message)
    }
}

/// Splitting an array into fixed-size slices.
extension Array {
    /// Consecutive slices of `count` elements; the last one may be shorter.
    fileprivate func chunks(ofCount count: Int) -> [ArraySlice<Element>] {
        stride(from: 0, to: self.count, by: count).map { self[$0..<Swift.min($0 + count, self.count)] }
    }
}

/// Unpadded URL-safe base64 (RFC 4648 section 5 without padding).
enum Base64URLText {
    /// The alphabet.
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)

    /// Encodes `bytes`.
    static func encode(_ bytes: [UInt8]) -> String {
        let characters = bytes.chunks(ofCount: 3).flatMap { chunk -> [UInt8] in
            let value = chunk.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } << (8 * UInt32(3 - chunk.count))
            return (0...chunk.count).map { alphabet[Int((value >> (18 - 6 * UInt32($0))) & 0x3F)] }
        }
        return String(decoding: characters, as: UTF8.self)
    }
}
