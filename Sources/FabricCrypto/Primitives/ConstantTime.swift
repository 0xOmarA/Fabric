package import FabricCore

/// Operations on secret material whose running time does not depend on the secret (EI 1.3, C65).
///
/// MAC checks, key-check values and secret Base64 all go through here, so no early-exit comparison or
/// table-indexed decoding of secret bytes exists elsewhere in the target.
///
/// ```swift
/// guard ConstantTime.equal(expectedMac, received) == .equal else { throw .badMac }
/// ```
package enum ConstantTime {
    /// Compares two byte sequences without data-dependent branches or early exit; lengths are public.
    package static func equal(_ secret: SecretBytes, _ other: [UInt8]) -> ByteEquality {
        secret.withSecretBytes { equal($0, other) }
    }

    /// Compares two byte arrays in time that depends only on their lengths.
    package static func equal(_ lhs: [UInt8], _ rhs: [UInt8]) -> ByteEquality {
        guard lhs.count == rhs.count else {
            return .different
        }
        let difference = zip(lhs, rhs).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) }
        return difference == 0 ? .equal : .different
    }

    /// Decodes Base64 (padded, when `padding` allows it, or unpadded) without table lookups indexed by
    /// secret data.
    package static func decodeBase64(_ text: String, padding: Base64Padding = .optional) throws(KeyValidationError)
        -> SecretBytes
    {
        do {
            var decoded = try Base64Core.decode(Array(text.utf8), padding: padding)
            defer { decoded.replaceSubrange(decoded.indices, with: repeatElement(0, count: decoded.count)) }
            return SecretBytes(decoded)
        } catch {
            throw .badEncoding
        }
    }

    /// The unpadded Base64 encoding of a secret, itself secret (for example a session key placed inside an
    /// Olm payload).
    package static func encodeBase64(_ secret: SecretBytes) -> SecretBytes {
        secret.withSecretBytes { bytes in
            var encoded = Base64Core.encode(bytes)
            defer { encoded.replaceSubrange(encoded.indices, with: repeatElement(0, count: encoded.count)) }
            return SecretBytes(encoded)
        }
    }

    /// Whether every byte of a secret is zero, computed without early exit (non-contributory agreements).
    package static func isAllZero(_ secret: SecretBytes) -> ZeroCheck {
        secret.withSecretBytes { bytes in
            bytes.reduce(UInt8(0)) { $0 | $1 } == 0 ? .allZero : .nonZero
        }
    }
}

/// The result of a constant-time comparison.
package enum ByteEquality: Sendable, Equatable {
    /// The sequences are identical.
    case equal
    /// The sequences differ in length or content.
    case different
}

/// Whether a secret consists only of zero bytes.
package enum ZeroCheck: Sendable, Equatable {
    /// Every byte is zero.
    case allZero
    /// At least one byte is not zero.
    case nonZero
}
