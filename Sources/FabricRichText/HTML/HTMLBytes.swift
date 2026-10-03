/// Byte classes of the HTML tokenizer and the link scanner, all ASCII-only so the result never depends on the
/// Unicode tables of the running macOS (ES 1.7.4: the same on every version).
enum HTMLBytes {
    /// HTML's ASCII whitespace: tab, LF, FF, CR and space.
    static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0C || byte == 0x0D
    }

    /// HTML's ASCII whitespace as a character, for splitting strings.
    static func isWhitespace(_ character: Character) -> Bool {
        character.utf8.count == 1 && character.utf8.allSatisfy(isWhitespace)
    }

    /// `A-Z a-z`.
    static func isASCIIAlpha(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte | 0x20)
    }

    /// `0-9`.
    static func isASCIIDigit(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    }

    /// `A-Z a-z 0-9`.
    static func isASCIIAlphanumeric(_ byte: UInt8) -> Bool {
        isASCIIAlpha(byte) || isASCIIDigit(byte)
    }

    /// The byte with `A-Z` mapped to `a-z`.
    static func asciiLowercased(_ byte: UInt8) -> UInt8 {
        (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) ? byte | 0x20 : byte
    }

    /// The value of a hexadecimal digit, either case.
    static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
        default: nil
        }
    }

    /// The lower-case hexadecimal digit of the low four bits of `value`.
    static func hexDigit(_ value: UInt8) -> UInt8 {
        let nibble = value & 0x0F
        return nibble < 10 ? UInt8(ascii: "0") + nibble : UInt8(ascii: "a") + nibble - 10
    }

    /// The upper-case hexadecimal digit of the low four bits of `value`, as percent-encoding writes it.
    static func upperHexDigit(_ value: UInt8) -> UInt8 {
        let nibble = value & 0x0F
        return nibble < 10 ? UInt8(ascii: "0") + nibble : UInt8(ascii: "A") + nibble - 10
    }

    /// Whether `bytes` starts with `prefix`, comparing ASCII letters without case.
    static func hasCaseInsensitivePrefix(_ bytes: some Collection<UInt8>, _ prefix: [UInt8]) -> Bool {
        bytes.count >= prefix.count && zip(bytes, prefix).allSatisfy { asciiLowercased($0) == asciiLowercased($1) }
    }

    /// Appends the UTF-8 bytes of a scalar to `bytes`.
    static func appendUTF8(_ scalar: Unicode.Scalar, to bytes: inout [UInt8]) {
        UTF8.encode(scalar) { bytes.append($0) }
    }
}
