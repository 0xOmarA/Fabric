package import FabricCore

/// RFC 5869 HKDF-SHA-256 built on `HMAC<SHA256>` so no key bytes are read through unsafe APIs (EI 1.3).
///
/// Olm derives its root and chain keys (`OLM_ROOT`, `OLM_RATCHET`) and every message's AES and HMAC keys
/// (`OLM_KEYS`) with it; Megolm derives per-message keys (`MEGOLM_KEYS`).
///
/// ```swift
/// let keys = HKDF.sha256(input: messageKey, salt: .zero, info: Array("OLM_KEYS".utf8), length: .cipherKeys)
/// ```
package enum HKDF {
    /// Derives `length` bytes; `salt` of `.zero` means 32 zero bytes (the spec's "default salt").
    package static func sha256(input: SecretBytes, salt: HKDFSalt, info: [UInt8], length: HKDFOutputLength)
        -> SecretBytes
    {
        let saltKey =
            switch salt {
            case .zero: SecretBytes(Array(repeating: 0, count: HMACSHA256.length))
            case .key(let key): key
            }
        let pseudorandomKey = input.withSecretBytes { HMACSHA256.derive(key: saltKey, message: $0) }
        let blocks = (length.value + HMACSHA256.length - 1) / HMACSHA256.length
        let expanded = (1...blocks).reduce(into: [[UInt8]]()) { produced, counter in
            let previous = produced.last ?? []
            produced.append(HMACSHA256.tag(key: pseudorandomKey, message: previous + info + [UInt8(counter)]))
        }
        var output = Array(expanded.joined().prefix(length.value))
        defer { output.replaceSubrange(output.indices, with: repeatElement(0, count: output.count)) }
        return SecretBytes(output)
    }
}

/// The salt of an HKDF extraction.
package enum HKDFSalt: Sendable {
    /// HashLen zero bytes, the RFC's default when no salt is given.
    case zero
    /// A secret salt, such as Olm's previous root key.
    case key(SecretBytes)
}

/// A valid HKDF-SHA-256 output length: 1 to 255 × 32 bytes (RFC 5869 section 2.3).
package struct HKDFOutputLength: Sendable, Hashable {
    /// The number of bytes.
    package let value: Int

    /// The longest output RFC 5869 allows for SHA-256.
    package static let maximum = 255 * HMACSHA256.length

    /// 32 bytes: one key.
    package static let key = HKDFOutputLength(checked: 32)
    /// 64 bytes: a root key and a chain key (`OLM_ROOT`, `OLM_RATCHET`).
    package static let rootAndChain = HKDFOutputLength(checked: 64)
    /// 80 bytes: an AES-256 key, an HMAC key and a 16-byte IV (`OLM_KEYS`, `MEGOLM_KEYS`).
    package static let cipherKeys = HKDFOutputLength(checked: 80)

    /// Validates a length.
    package init(_ value: Int) throws(HKDFError) {
        guard (1...Self.maximum).contains(value) else {
            throw .invalidLength(value)
        }
        self.value = value
    }

    /// Wraps a length known to be in range (the named constants above).
    private init(checked value: Int) {
        self.value = value
    }
}

/// Why an HKDF output length was refused.
package enum HKDFError: Error, Sendable, Equatable {
    /// Outside 1 to 8,160 bytes.
    case invalidLength(Int)
}
