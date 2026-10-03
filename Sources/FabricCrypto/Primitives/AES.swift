package import FabricCore

/// AES-256 in CBC mode with strict PKCS#7 padding, as Olm, Megolm and the backup cipher use it (EI 1.3).
///
/// Decryption refuses malformed padding instead of guessing, as vodozemac does (element-meta#2338); every
/// protocol checks its MAC before it decrypts, so the padding check is never an oracle.
///
/// ```swift
/// let ciphertext = try AESCBC.encrypt(key: keys.aes, iv: keys.iv, plaintext: payload)
/// ```
package enum AESCBC {
    /// Pads `plaintext` with PKCS#7 and encrypts it; the output is one to sixteen bytes longer.
    package static func encrypt(key: AES256Key, iv: AESBlock, plaintext: [UInt8]) throws(CipherError) -> [UInt8] {
        let padding = AESBlock.length - plaintext.count % AESBlock.length
        let padded = plaintext + Array(repeating: UInt8(padding), count: padding)
        return try key.secret.withSecretBytes { keyBytes throws(CipherError) in
            try CommonCryptoShim.cbc(.encrypt, key: keyBytes, iv: iv.bytes, input: padded)
        }
    }

    /// Decrypts and removes PKCS#7 padding, refusing a ciphertext that is empty, not whole blocks, or
    /// padded wrongly.
    package static func decrypt(key: AES256Key, iv: AESBlock, ciphertext: [UInt8]) throws(CipherError) -> SecretBytes {
        guard !ciphertext.isEmpty, ciphertext.count % AESBlock.length == 0 else {
            throw .invalidCiphertextLength(ciphertext.count)
        }
        var padded = try key.secret.withSecretBytes { keyBytes throws(CipherError) in
            try CommonCryptoShim.cbc(.decrypt, key: keyBytes, iv: iv.bytes, input: ciphertext)
        }
        defer { padded.replaceSubrange(padded.indices, with: repeatElement(0, count: padded.count)) }
        let padding = Int(padded.last ?? 0)
        let tail = padded.suffix(AESBlock.length).enumerated()
        let mismatch = tail.reduce(UInt8(0)) { result, byte in
            let inPadding = byte.offset >= AESBlock.length - padding
            return result | (inPadding ? byte.element ^ UInt8(truncatingIfNeeded: padding) : 0)
        }
        guard (1...AESBlock.length).contains(padding), mismatch == 0 else {
            throw .badPadding
        }
        return SecretBytes(Array(padded.dropLast(padding)))
    }
}

/// AES-256 in CTR mode with a 128-bit big-endian counter (key export, SSSS, attachments).
///
/// The keystream position is an explicit byte offset, so a stream can be processed in chunks of any size
/// without carrying cipher state: chunk k starts at the sum of the earlier chunk lengths.
package enum AESCTR {
    /// XORs `input` with the keystream that starts `offset` bytes after the initial counter block `iv`.
    package static func apply(key: AES256Key, iv: AESBlock, offset: UInt64 = 0, to input: [UInt8]) throws(CipherError)
        -> [UInt8]
    {
        let skip = Int(offset % UInt64(AESBlock.length))
        let counter = iv.advanced(by: offset / UInt64(AESBlock.length))
        let aligned = Array(repeating: 0, count: skip) + input
        let output = try key.secret.withSecretBytes { keyBytes throws(CipherError) in
            try keystream(keyBytes, counter: counter, input: aligned[...])
        }
        return Array(output.dropFirst(skip))
    }

    /// Runs CommonCrypto's CTR over `input`. CommonCrypto increments only the low 64 bits of the counter,
    /// so a run that would wrap them is split at the wrap and the rest restarts from the carried 128-bit
    /// counter; the result is the same keystream as a full 128-bit counter (OpenSSL's, pyca's).
    private static func keystream(_ key: [UInt8], counter: AESBlock, input: ArraySlice<UInt8>) throws(CipherError)
        -> [UInt8]
    {
        let blocksAfterCurrent = UInt64.max - counter.low64
        let wrapsWithin: UInt64? =
            blocksAfterCurrent < UInt64(Int.max / AESBlock.length) ? (blocksAfterCurrent + 1) * UInt64(AESBlock.length) : nil
        guard let limit = wrapsWithin, UInt64(input.count) > limit else {
            return try CommonCryptoShim.ctr(key: key, counter: counter.bytes, input: Array(input))
        }
        let head = try CommonCryptoShim.ctr(key: key, counter: counter.bytes, input: Array(input.prefix(Int(limit))))
        let tail = try keystream(key, counter: counter.advanced(by: blocksAfterCurrent + 1), input: input.dropFirst(Int(limit)))
        return head + tail
    }
}

/// PBKDF2 with HMAC-SHA-512 (key export passphrases, SSSS passphrase keys).
package enum PBKDF2 {
    /// The longest output accepted; real callers derive 32 or 64 bytes.
    package static let maximumLength = 1_024

    /// Derives `length` bytes from a passphrase's exact UTF-8 bytes (backbone 8.6).
    package static func sha512(password: SecretBytes, salt: [UInt8], rounds: PBKDF2Rounds, length: Int)
        throws(CipherError) -> SecretBytes
    {
        guard (1...maximumLength).contains(length) else {
            throw .invalidOutputLength(length)
        }
        return try password.withSecretBytes { passwordBytes throws(CipherError) in
            var derived = try CommonCryptoShim.pbkdf2SHA512(
                password: passwordBytes, salt: salt, rounds: rounds.value, length: length)
            defer { derived.replaceSubrange(derived.indices, with: repeatElement(0, count: derived.count)) }
            return SecretBytes(derived)
        }
    }
}

/// A 256-bit AES key.
package struct AES256Key: Sendable, CustomReflectable {
    /// The 32 key bytes.
    package let secret: SecretBytes

    /// Validates the length.
    package init(_ secret: SecretBytes) throws(CipherError) {
        guard secret.count == 32 else {
            throw .invalidKeyLength(secret.count)
        }
        self.secret = secret
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// One 16-byte AES block: a CBC initialisation vector or a CTR initial counter.
package struct AESBlock: Sendable, Hashable {
    /// The 16 bytes.
    package let bytes: [UInt8]

    /// The AES block length.
    package static let length = 16

    /// Validates the length.
    package init(_ bytes: [UInt8]) throws(CipherError) {
        guard bytes.count == Self.length else {
            throw .invalidBlockLength(bytes.count)
        }
        self.bytes = bytes
    }

    /// The block read as a 128-bit big-endian counter and increased by `blocks`, wrapping at 2^128.
    func advanced(by blocks: UInt64) -> AESBlock {
        let sum = bytes.reversed().enumerated().reduce(into: (digits: [UInt8](), carry: UInt64(0))) { state, byte in
            let addend = byte.offset < 8 ? (blocks >> (8 * byte.offset)) & 0xFF : 0
            let total = UInt64(byte.element) + addend + state.carry
            state.digits.append(UInt8(truncatingIfNeeded: total))
            state.carry = total >> 8
        }
        return AESBlock(checked: sum.digits.reversed())
    }

    /// The low 64 bits of the block read as a big-endian counter.
    var low64: UInt64 {
        bytes.suffix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }

    /// Wraps 16 bytes produced inside this type.
    private init(checked bytes: [UInt8]) {
        self.bytes = bytes
    }
}

/// A valid PBKDF2 iteration count: 1 to 2^32 − 1.
package struct PBKDF2Rounds: Sendable, Hashable {
    /// The iteration count.
    package let value: UInt32

    /// Validates a count.
    package init(_ value: Int) throws(CipherError) {
        guard value >= 1, let rounds = UInt32(exactly: value) else {
            throw .invalidRounds(value)
        }
        self.value = rounds
    }
}

/// Why an AES or PBKDF2 operation failed.
package enum CipherError: Error, Sendable, Equatable {
    /// The key is not 32 bytes.
    case invalidKeyLength(Int)
    /// The IV or counter block is not 16 bytes.
    case invalidBlockLength(Int)
    /// A CBC ciphertext that is empty or not a whole number of blocks.
    case invalidCiphertextLength(Int)
    /// PKCS#7 padding is malformed.
    case badPadding
    /// The PBKDF2 iteration count is outside 1 to 2^32 − 1.
    case invalidRounds(Int)
    /// A PBKDF2 output length outside 1 to `PBKDF2.maximumLength`.
    case invalidOutputLength(Int)
    /// CommonCrypto returned this status.
    case commonCrypto(Int32)
}
