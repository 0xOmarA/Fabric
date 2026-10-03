/// How a string's raw bytes relate to its value; the classification `JSONDocument.parse` records.
///
/// Signature verification is strict about it (backbone 8.4): a repaired string cannot be verified,
/// because its decoded value is not what the sender signed.
package enum JSONStringForm: Sendable, Equatable {
    /// The bytes between the quotes are valid UTF-8 without escapes: they are the value.
    case plain
    /// The string contains escapes and no defect.
    case escaped
    /// The string contains invalid UTF-8 or a lone surrogate escape; those decode to U+FFFD.
    case repaired
}

/// Decodes the bytes of a JSON string token into its value.
enum JSONStringDecoding {
    /// The UTF-8 bytes of the value of the string token at `start..<end` (quotes included).
    ///
    /// Escapes are resolved, surrogate pairs combined, and lone surrogates and ill-formed UTF-8 replaced
    /// by U+FFFD (maximal subparts, as the Unicode standard recommends).
    static func valueBytes(_ bytes: [UInt8], start: Int, end: Int, form: JSONStringForm) -> [UInt8] {
        let content = (start + 1)..<(end - 1)
        switch form {
        case .plain:
            return Array(bytes[content])
        case .escaped, .repaired:
            return Array(string(bytes, start: start, end: end, form: form).utf8)
        }
    }

    /// The value of the string token at `start..<end` (quotes included).
    static func string(_ bytes: [UInt8], start: Int, end: Int, form: JSONStringForm) -> String {
        let content = bytes[(start + 1)..<(end - 1)]
        switch form {
        case .plain:
            return String(decoding: content, as: UTF8.self)
        case .escaped, .repaired:
            return String(decoding: unescape(content), as: UTF8.self)
        }
    }

    /// Resolves escapes, leaving raw bytes (valid or not) for the final UTF-8 decoding to repair.
    private static func unescape(_ content: ArraySlice<UInt8>) -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(content.count)
        var index = content.startIndex
        var pendingHigh: PendingSurrogate = .none
        while index < content.endIndex {
            let byte = content[index]
            guard byte == UInt8(ascii: "\\") else {
                flush(&pendingHigh, into: &output)
                output.append(byte)
                index += 1
                continue
            }
            let marker = content[index + 1]
            index += 2
            guard marker == UInt8(ascii: "u") else {
                flush(&pendingHigh, into: &output)
                output.append(simpleEscapeValue(marker))
                continue
            }
            let unit = content[index..<(index + 4)].reduce(UInt32(0)) { value, digit in
                value << 4 | UInt32(JSONHex.value(of: digit) ?? 0)
            }
            index += 4
            switch unit {
            case 0xD800...0xDBFF:
                flush(&pendingHigh, into: &output)
                pendingHigh = .high(unit)
            case 0xDC00...0xDFFF:
                switch pendingHigh {
                case .high(let high):
                    appendScalar(0x10000 + ((high - 0xD800) << 10) + (unit - 0xDC00), into: &output)
                    pendingHigh = .none
                case .none:
                    output.append(contentsOf: replacementCharacter)
                }
            default:
                flush(&pendingHigh, into: &output)
                appendScalar(unit, into: &output)
            }
        }
        flush(&pendingHigh, into: &output)
        return output
    }

    /// The byte a single-character escape stands for.
    private static func simpleEscapeValue(_ marker: UInt8) -> UInt8 {
        switch marker {
        case UInt8(ascii: "b"): 0x08
        case UInt8(ascii: "f"): 0x0C
        case UInt8(ascii: "n"): 0x0A
        case UInt8(ascii: "r"): 0x0D
        case UInt8(ascii: "t"): 0x09
        default: marker
        }
    }

    /// Emits U+FFFD for a high surrogate that found no low half.
    private static func flush(_ pending: inout PendingSurrogate, into output: inout [UInt8]) {
        switch pending {
        case .high:
            output.append(contentsOf: replacementCharacter)
            pending = .none
        case .none:
            break
        }
    }

    /// Appends the UTF-8 encoding of a scalar value that is not a surrogate.
    private static func appendScalar(_ value: UInt32, into output: inout [UInt8]) {
        guard let scalar = Unicode.Scalar(value) else {
            output.append(contentsOf: replacementCharacter)
            return
        }
        output.append(contentsOf: UTF8.encode(scalar).map { Array($0) } ?? replacementCharacter)
    }

    /// The UTF-8 bytes of U+FFFD.
    private static let replacementCharacter: [UInt8] = [0xEF, 0xBF, 0xBD]
}

/// A high surrogate escape waiting for its low half while unescaping.
private enum PendingSurrogate {
    /// Nothing pending.
    case none
    /// The UTF-16 value of the pending high surrogate.
    case high(UInt32)
}
