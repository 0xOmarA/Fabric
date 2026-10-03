package import FabricCore

/// The spec's cryptographic key representation (appendix "Cryptographic key representation"; EI 1.3, 1.25):
/// how a recovery key (a secret-storage key) or a backup decryption key is shown to and read from the user.
///
/// Encoding prefixes the key with `0x8B 0x01`, appends the XOR of every byte as parity, encodes the result
/// in base58 with the Bitcoin alphabet and puts a space after every fourth character; a 32-byte key always
/// gives 48 characters starting with `Es`. Decoding ignores all whitespace and line breaks, then checks the
/// characters, the length (35 bytes), the prefix and the parity, each failure with its own case so the
/// recovery sheet can say what is wrong (`RecoveryValidation.malformed`, EI 1.25).
///
/// ```swift
/// let shown = RecoveryKeyCodec.encode(key.secret)            // "EsTc 8Kx2 ..."
/// let bytes = try RecoveryKeyCodec.decode(RecoveryKeyText(typed))
/// ```
package enum RecoveryKeyCodec {
    /// The two header bytes.
    static let prefix: [UInt8] = [0x8B, 0x01]
    /// The length of every key the representation carries in Matrix.
    package static let keyLength = 32

    /// The representation of `key`.
    package static func encode(_ key: SecretBytes) -> RecoveryKeyText {
        key.withSecretBytes { bytes in
            let framed = prefix + bytes
            var encoded = Base58.encode(framed + [framed.reduce(0, ^)])
            defer { encoded.replaceSubrange(encoded.indices, with: repeatElement(0, count: encoded.count)) }
            let grouped = stride(from: 0, to: encoded.count, by: 4).map { String(decoding: encoded.dropFirst($0).prefix(4), as: UTF8.self) }
            return RecoveryKeyText(grouped.joined(separator: " "))
        }
    }

    /// The 32 key bytes a typed representation stands for.
    package static func decode(_ text: RecoveryKeyText) throws(RecoveryKeyFormatError) -> SecretBytes {
        let symbols = text.revealForRecovery().unicodeScalars.filter { !$0.properties.isWhitespace }
        guard symbols.allSatisfy(\.isASCII) else {
            throw .invalidCharacter
        }
        var decoded = try Base58.decode(symbols.map { UInt8(truncatingIfNeeded: $0.value) })
        defer { decoded.replaceSubrange(decoded.indices, with: repeatElement(0, count: decoded.count)) }
        guard decoded.count == prefix.count + keyLength + 1 else {
            throw .wrongLength(decoded.count)
        }
        guard decoded.starts(with: prefix) else {
            throw .wrongPrefix
        }
        guard decoded.reduce(0, ^) == 0 else {
            throw .wrongParity
        }
        return SecretBytes(Array(decoded.dropFirst(prefix.count).prefix(keyLength)))
    }
}

/// Base58 with the Bitcoin alphabet, as big-number base conversion over byte arrays.
///
/// Leading zero bytes become leading `1` characters and back. The arithmetic runs over every digit for
/// every input symbol, so its time depends on the length, not on the key's value, apart from the count of
/// leading zero bytes, which a recovery key's fixed `0x8B` prefix rules out.
enum Base58 {
    /// The alphabet: digits and letters without `0`, `O`, `I` and `l`.
    private static let alphabet = Array("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz".utf8)

    /// The ASCII characters encoding `bytes`.
    static func encode(_ bytes: [UInt8]) -> [UInt8] {
        let zeros = bytes.prefix { $0 == 0 }.count
        let digits = bytes.dropFirst(zeros).reduce(into: [Int]()) { digits, byte in
            digits = convert(digits, adding: Int(byte), base: 256, into: 58)
        }
        return Array(repeating: alphabet[0], count: zeros) + digits.reversed().map { alphabet[$0] }
    }

    /// The bytes encoded by the ASCII characters `symbols`.
    static func decode(_ symbols: [UInt8]) throws(RecoveryKeyFormatError) -> [UInt8] {
        let values = try symbols.map { symbol throws(RecoveryKeyFormatError) in
            guard let value = alphabet.firstIndex(of: symbol) else {
                throw .invalidCharacter
            }
            return value
        }
        let zeros = values.prefix { $0 == 0 }.count
        let digits = values.dropFirst(zeros).reduce(into: [Int]()) { digits, value in
            digits = convert(digits, adding: value, base: 58, into: 256)
        }
        return Array(repeating: 0, count: zeros) + digits.reversed().map { UInt8(truncatingIfNeeded: $0) }
    }

    /// `digits` (little-endian, in base `output`) multiplied by `base` with `value` added, still in base
    /// `output`.
    private static func convert(_ digits: [Int], adding value: Int, base: Int, into output: Int) -> [Int] {
        digits.reduce(into: Conversion(carry: value)) { $0.push($1, base: base, output: output) }.finished(output: output)
    }

    /// One multiply-and-add pass over the digits: the digits produced so far and the carry into the next.
    private struct Conversion {
        /// The digits produced so far, little-endian.
        var digits: [Int] = []
        /// What carries into the next digit.
        var carry: Int

        /// Takes the next old digit.
        mutating func push(_ digit: Int, base: Int, output: Int) {
            digits.append((digit * base + carry) % output)
            carry = (digit * base + carry) / output
        }

        /// The digits followed by the remaining carry written out in base `output`.
        func finished(output: Int) -> [Int] {
            digits + sequence(first: carry) { $0 / output }.prefix { $0 > 0 }.map { $0 % output }
        }
    }
}

/// Why a typed recovery key cannot be decoded.
package enum RecoveryKeyFormatError: Error, Sendable, Equatable {
    /// A character outside the base58 alphabet (after whitespace is removed).
    case invalidCharacter
    /// The decoded bytes are not 35 (prefix, 32 key bytes, parity).
    case wrongLength(Int)
    /// The first two bytes are not `0x8B 0x01`.
    case wrongPrefix
    /// The parity byte does not match.
    case wrongParity
}
