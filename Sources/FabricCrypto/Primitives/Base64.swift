/// Standard-alphabet Base64 as Matrix uses it: unpadded on output, padded or unpadded on input (EI 1.3).
///
/// Decoding is as strict as vodozemac's: only the standard alphabet, padding either absent or complete,
/// and the unused low bits of the last character zero, so every byte string has exactly one accepted
/// unpadded spelling. Where vodozemac refuses padding altogether (signed Megolm session keys), callers
/// pass `.forbidden`. The same branch-free core serves public data here and secret data in
/// `ConstantTime.decodeBase64`, so there is one decoder to get right.
///
/// ```swift
/// let text = Base64.encode([0xDE, 0xAD])   // "3q0"
/// let bytes = try Base64.decode("3q0")     // [0xDE, 0xAD]
/// ```
package enum Base64 {
    /// The unpadded encoding of `bytes`.
    package static func encode(_ bytes: [UInt8]) -> String {
        String(decoding: Base64Core.encode(bytes), as: UTF8.self)
    }

    /// The bytes `text` encodes; `padding` says whether trailing `=` may complete the last group.
    package static func decode(_ text: String, padding: Base64Padding = .optional) throws(Base64Error) -> [UInt8] {
        try Base64Core.decode(Array(text.utf8), padding: padding)
    }
}

/// Whether a decoder accepts `=` padding.
package enum Base64Padding: Sendable, Equatable {
    /// Padded and unpadded input are both accepted.
    case optional
    /// Only unpadded input is accepted.
    case forbidden
}

/// The branch-free Base64 transform shared by `Base64` and `ConstantTime`.
///
/// Character classes are computed with arithmetic on the character value instead of table lookups or
/// branches, so the time taken does not depend on the (possibly secret) data, only on its length and on
/// where the padding starts, both of which are public (C65, vodozemac#156).
enum Base64Core {
    /// The unpadded ASCII encoding of `bytes`.
    static func encode(_ bytes: [UInt8]) -> [UInt8] {
        stride(from: 0, to: bytes.count, by: 3).flatMap { start in
            let chunk = bytes[start..<min(start + 3, bytes.count)].map(Int32.init)
            let first = chunk[0]
            let second = chunk.count > 1 ? chunk[1] : 0
            let third = chunk.count > 2 ? chunk[2] : 0
            let symbols = [
                first >> 2, ((first << 4) | (second >> 4)) & 63, ((second << 2) | (third >> 6)) & 63, third & 63,
            ]
            return symbols.prefix(chunk.count + 1).map(encodeSymbol)
        }
    }

    /// The bytes encoded by the ASCII characters `text`, padded (when `padding` allows it) or unpadded.
    static func decode(_ text: [UInt8], padding policy: Base64Padding) throws(Base64Error) -> [UInt8] {
        let symbols = try unpadded(text, policy: policy)
        guard symbols.count % 4 != 1 else {
            throw .invalidLength
        }
        let values = symbols.map { decodeSymbol(Int32($0)) }
        let invalid = values.reduce(Int32(0)) { $0 | ($1 >> 8) }
        let decoded = stride(from: 0, to: values.count, by: 4).flatMap { start in
            let group = Array(values[start..<min(start + 4, values.count)]) + [0, 0, 0]
            let packed = (group[0] << 18) | (group[1] << 12) | (group[2] << 6) | group[3]
            let produced = min(start + 4, values.count) - start - 1
            return [packed >> 16, packed >> 8, packed].prefix(produced).map { UInt8(truncatingIfNeeded: $0) }
        }
        guard invalid == 0 else {
            throw .invalidCharacter
        }
        guard trailingBits(of: values) == 0 else {
            throw .nonCanonicalTrailingBits
        }
        return decoded
    }

    /// `text` without its padding, after checking that padding, if present and allowed, completes the last
    /// group.
    private static func unpadded(_ text: [UInt8], policy: Base64Padding) throws(Base64Error) -> ArraySlice<UInt8> {
        let padding = text.reversed().prefix { $0 == UInt8(ascii: "=") }.count
        guard padding > 0 else {
            return text[...]
        }
        guard policy == .optional else {
            throw .invalidPadding
        }
        let symbols = text.dropLast(padding)
        guard text.count % 4 == 0, padding <= 2, (symbols.count + padding) % 4 == 0, symbols.count % 4 != 1 else {
            throw .invalidPadding
        }
        return symbols
    }

    /// The bits of the last symbol that encode no output byte; non-zero means a second spelling.
    private static func trailingBits(of values: [Int32]) -> Int32 {
        switch (values.count % 4, values.last) {
        case (2, let last?): last & 0x0F
        case (3, let last?): last & 0x03
        case (_, _): 0
        }
    }

    /// The six-bit value of an ASCII character, or a negative number when it is outside the alphabet.
    ///
    /// Each term is all ones exactly when `c` lies in one range (the AND of two small numbers is negative
    /// only when both are), and then contributes that range's offset plus one; the initial `-1` cancels the
    /// plus one, so an unmatched character stays negative.
    private static func decodeSymbol(_ c: Int32) -> Int32 {
        var value: Int32 = -1
        value &+= (((0x40 &- c) & (c &- 0x5B)) >> 8) & (c &- 64)
        value &+= (((0x60 &- c) & (c &- 0x7B)) >> 8) & (c &- 70)
        value &+= (((0x2F &- c) & (c &- 0x3A)) >> 8) & (c &+ 5)
        value &+= (((0x2A &- c) & (c &- 0x2C)) >> 8) & 63
        value &+= (((0x2E &- c) & (c &- 0x30)) >> 8) & 64
        return value
    }

    /// The ASCII character for a six-bit value, chosen by adding range offsets selected arithmetically.
    private static func encodeSymbol(_ value: Int32) -> UInt8 {
        var offset: Int32 = 0x41
        offset &+= ((25 &- value) >> 8) & 6
        offset &-= ((51 &- value) >> 8) & 75
        offset &-= ((61 &- value) >> 8) & 15
        offset &+= ((62 &- value) >> 8) & 3
        return UInt8(truncatingIfNeeded: value &+ offset)
    }
}

/// Why a Base64 string was refused.
package enum Base64Error: Error, Sendable, Equatable {
    /// One leftover character cannot encode a byte.
    case invalidLength
    /// A character outside the standard alphabet (including URL-safe `-`, `_` and whitespace).
    case invalidCharacter
    /// Padding that is partial, excessive or in the middle.
    case invalidPadding
    /// The unused low bits of the last character are not zero.
    case nonCanonicalTrailingBits
}
