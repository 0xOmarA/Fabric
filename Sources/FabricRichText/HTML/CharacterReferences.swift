/// Decoding of `&name;`, `&#123;` and `&#x1F600;` references, exactly once (ES 1.7.3, RENDER-07).
///
/// Follows the WHATWG character reference state: the longest name in the generated table wins; legacy names
/// decode without a `;` except inside an attribute value when the next character is `=` or alphanumeric;
/// numeric references to zero, surrogates or values above U+10FFFF become U+FFFD and the C1 range maps
/// through the Windows-1252 table; anything that is not a reference stays literal text.
enum CharacterReferences {
    /// Where a reference appears, which changes how legacy names without `;` are read.
    enum Context {
        /// Text content.
        case text
        /// An attribute value.
        case attribute
    }

    /// Decodes the reference at `start` (where `bytes[start]` is `&`) without reading at or past `end`,
    /// appends its replacement (or a literal `&`) to `output` and returns the number of bytes consumed, at
    /// least one.
    static func decode(
        _ bytes: [UInt8], at start: Int, end: Int, context: Context, into output: inout [UInt8]
    ) -> Int {
        let next = start + 1
        guard next < end else {
            output.append(UInt8(ascii: "&"))
            return 1
        }
        return bytes[next] == UInt8(ascii: "#")
            ? decodeNumeric(bytes, at: start, end: end, into: &output)
            : decodeNamed(bytes, at: start, end: end, context: context, into: &output)
    }

    /// Decodes `&#digits;` or `&#xhex;`; without digits the `&` stays literal.
    private static func decodeNumeric(_ bytes: [UInt8], at start: Int, end: Int, into output: inout [UInt8]) -> Int {
        let marker = start + 2
        let radix: Radix =
            marker < end && HTMLBytes.asciiLowercased(bytes[marker]) == UInt8(ascii: "x") ? .hexadecimal : .decimal
        let digitsStart = radix == .hexadecimal ? marker + 1 : marker
        var index = digitsStart
        var value: UInt32 = 0
        while index < end, let digit = radix.digitValue(bytes[index]) {
            value = min(value * radix.base + UInt32(digit), outOfRange)
            index += 1
        }
        guard index > digitsStart else {
            output.append(UInt8(ascii: "&"))
            return 1
        }
        if index < end, bytes[index] == UInt8(ascii: ";") {
            index += 1
        }
        HTMLBytes.appendUTF8(scalar(forNumericValue: value), to: &output)
        return index - start
    }

    /// Decodes a named reference, longest match first.
    private static func decodeNamed(
        _ bytes: [UInt8], at start: Int, end: Int, context: Context, into output: inout [UInt8]
    ) -> Int {
        let nameStart = start + 1
        let limit = min(end, nameStart + NamedCharacterReferences.longestName)
        let nameEnd = bytes[nameStart..<limit].firstIndex { !HTMLBytes.isASCIIAlphanumeric($0) } ?? limit
        let name = bytes[nameStart..<nameEnd]
        if !name.isEmpty, nameEnd < end, bytes[nameEnd] == UInt8(ascii: ";"),
            let replacement = NamedCharacterReferences.table[String(decoding: name, as: UTF8.self) + ";"]
        {
            output.append(contentsOf: replacement.utf8)
            return nameEnd + 1 - start
        }
        let longest = min(name.count, NamedCharacterReferences.longestLegacyName)
        for length in stride(from: longest, through: 1, by: -1) {
            let prefix = name.prefix(length)
            guard let replacement = NamedCharacterReferences.table[String(decoding: prefix, as: UTF8.self)] else {
                continue
            }
            let after = nameStart + length
            if context == .attribute, after < end,
                bytes[after] == UInt8(ascii: "=") || HTMLBytes.isASCIIAlphanumeric(bytes[after])
            {
                break
            }
            output.append(contentsOf: replacement.utf8)
            return 1 + length
        }
        output.append(UInt8(ascii: "&"))
        return 1
    }

    /// A value past U+10FFFF; accumulation saturates here so a long digit run cannot overflow.
    private static let outOfRange: UInt32 = 0x11_0000

    /// The notation of a numeric reference.
    private enum Radix {
        /// `&#123;`.
        case decimal
        /// `&#x7B;`.
        case hexadecimal

        /// The base of the notation.
        var base: UInt32 {
            switch self {
            case .decimal: 10
            case .hexadecimal: 16
            }
        }

        /// The value of a digit of the notation.
        func digitValue(_ byte: UInt8) -> UInt8? {
            switch self {
            case .decimal: HTMLBytes.isASCIIDigit(byte) ? byte - UInt8(ascii: "0") : nil
            case .hexadecimal: HTMLBytes.hexValue(byte)
            }
        }
    }

    /// The scalar a numeric reference stands for.
    static func scalar(forNumericValue value: UInt32) -> Unicode.Scalar {
        switch value {
        case 0, 0xD800...0xDFFF, outOfRange...: replacementCharacter
        case 0x80...0x9F: windows1252[value].flatMap(Unicode.Scalar.init) ?? Unicode.Scalar(value) ?? replacementCharacter
        default: Unicode.Scalar(value) ?? replacementCharacter
        }
    }

    /// U+FFFD.
    static let replacementCharacter: Unicode.Scalar = "\u{FFFD}"

    /// The WHATWG replacements of numeric references in the C1 range.
    private static let windows1252: [UInt32: UInt32] = [
        0x80: 0x20AC, 0x82: 0x201A, 0x83: 0x0192, 0x84: 0x201E, 0x85: 0x2026, 0x86: 0x2020, 0x87: 0x2021,
        0x88: 0x02C6, 0x89: 0x2030, 0x8A: 0x0160, 0x8B: 0x2039, 0x8C: 0x0152, 0x8E: 0x017D, 0x91: 0x2018,
        0x92: 0x2019, 0x93: 0x201C, 0x94: 0x201D, 0x95: 0x2022, 0x96: 0x2013, 0x97: 0x2014, 0x98: 0x02DC,
        0x99: 0x2122, 0x9A: 0x0161, 0x9B: 0x203A, 0x9C: 0x0153, 0x9E: 0x017E, 0x9F: 0x0178,
    ]
}
