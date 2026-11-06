package import FabricStore
import FabricCrypto

/// The activation token of an agent-access notice (agent access 4.4 step 4, 4.8): 16 random bytes the agent puts in
/// a request notice's payload, of which `access_request` keeps only the SHA-256 (covered by the row's MAC). Only a
/// click that carries the token whose hash is the row's opens the approval sheet; any other URL only selects the
/// request. Declared beside the client measurement because both roles read it and only this layer below them hashes.
package struct ActivationToken: Sendable, Hashable {
    /// The token's length in bytes.
    package static let length = 16

    /// Exactly 16 bytes.
    package let bytes: [UInt8]

    /// Wraps 16 bytes; any other count is refused.
    package init(bytes: [UInt8]) throws(IdentifierLengthError) {
        guard bytes.count == Self.length else {
            throw .wrongLength(bytes.count)
        }
        self.bytes = bytes
    }

    /// The SHA-256 the request row keeps.
    package var hash: [UInt8] {
        SHA256Digest.hash(bytes)
    }

    /// Whether this token hashes to `stored`, compared in time that depends only on the lengths.
    package func matches(_ stored: [UInt8]) -> Bool {
        ConstantTime.equal(hash, stored) == .equal
    }
}
