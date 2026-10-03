package import FabricCore

/// The one source of random key material in FabricCrypto (EI 1.3).
///
/// Production code draws from `SystemRandomNumberGenerator`, which is `arc4random_buf` on Darwin, a CSPRNG.
/// Every operation that needs randomness also has an overload taking a generator, so tests can pass a seeded
/// one (FabricTestDoubles) and get reproducible keys; nothing else in the target creates randomness.
///
/// ```swift
/// let seed = RandomBytes.secret(count: 32)
/// ```
package enum RandomBytes {
    /// `count` bytes from the system CSPRNG.
    package static func secret(count: Int) -> SecretBytes {
        var generator = SystemRandomNumberGenerator()
        return secret(count: count, using: &generator)
    }

    /// `count` bytes from `generator`, eight at a time; a negative count yields no bytes.
    package static func secret(count: Int, using generator: inout some RandomNumberGenerator) -> SecretBytes {
        SecretBytes(bytes(count: count, using: &generator))
    }

    /// Public random bytes (initialisation vectors, nonces) from `generator`.
    package static func bytes(count: Int, using generator: inout some RandomNumberGenerator) -> [UInt8] {
        let split = max(count, 0).quotientAndRemainder(dividingBy: 8)
        let words = split.quotient + (split.remainder == 0 ? 0 : 1)
        let drawn = (0..<words).flatMap { _ in
            let word = generator.next()
            return (0..<8).map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) }
        }
        return Array(drawn.prefix(max(count, 0)))
    }
}
