/// Two lowercase ASCII digits per byte. Wire and stored identifiers require that spelling.
/// Only readers of case-insensitive formats opt into uppercase input.
package enum Hexadecimal {
    /// Output alphabet, indexed by nibble.
    private static let digits = Array("0123456789abcdef".utf8)

    /// The canonical spelling, including leading zeros.
    package static func encode(_ bytes: [UInt8]) -> String {
        var text: [UInt8] = []
        text.reserveCapacity(bytes.count * 2)
        for byte in bytes {
            text.append(digits[Int(byte >> 4)])
            text.append(digits[Int(byte & 15)])
        }
        return String(decoding: text, as: UTF8.self)
    }

    /// Checks a fixed-width field without allocating its decoded bytes.
    package static func isLowercase(_ text: String, digits: Int) -> Bool {
        text.utf8.count == digits && text.utf8.allSatisfy { value($0, allowingUppercase: false) != nil }
    }

    /// Fails on a partial pair, an invalid digit or a different byte count than requested.
    package static func decode(_ text: String, count: Int? = nil, allowingUppercase: Bool = false) -> [UInt8]? {
        let length = text.utf8.count
        guard length.isMultiple(of: 2), count == nil || count == length / 2 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(length / 2)
        var digits = text.utf8.makeIterator()
        while let first = digits.next() {
            guard let high = value(first, allowingUppercase: allowingUppercase),
                let second = digits.next(), let low = value(second, allowingUppercase: allowingUppercase)
            else { return nil }
            bytes.append(high << 4 | low)
        }
        return bytes
    }

    /// Older stored IDs and search cursors parsed each pair with Swift's integer parser.
    /// Preserve its spelling rules (including a leading sign) only for those formats.
    package static func decodeStoredPairs(_ text: String) -> [UInt8]? {
        let digits = Array(text.utf8)
        guard digits.count.isMultiple(of: 2) else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(digits.count / 2)
        for offset in stride(from: 0, to: digits.count, by: 2) {
            let pair = String(decoding: digits[offset..<offset + 2], as: UTF8.self)
            guard let byte = UInt8(pair, radix: 16) else { return nil }
            bytes.append(byte)
        }
        return bytes
    }

    /// Reject non-ASCII lookalikes even on inputs that accept both cases.
    private static func value(_ digit: UInt8, allowingUppercase: Bool) -> UInt8? {
        switch digit {
        case 0x30...0x39: digit - 0x30
        case 0x61...0x66: digit - 0x61 + 10
        case 0x41...0x46 where allowingUppercase: digit - 0x41 + 10
        default: nil
        }
    }
}
