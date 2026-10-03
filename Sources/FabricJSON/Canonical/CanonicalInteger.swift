/// The canonical integer text of a JSON number (appendices, "Canonical JSON").
///
/// Works on the decimal text, never through `Double`, so `1e10` is exactly `10000000000` and
/// `9007199254740993` is refused instead of being rounded into range.
enum CanonicalInteger {
    /// The largest magnitude canonical JSON allows, 2^53 − 1.
    private static let maximum = Array("9007199254740991".utf8)

    /// The canonical text of a number in RFC 8259 grammar.
    static func text(of number: String) throws(CanonicalJSONError) -> [UInt8] {
        let parts = NumberParts(Array(number.utf8))
        let significant = Array((parts.integerDigits + parts.fractionDigits).drop { $0 == UInt8(ascii: "0") })
        guard !significant.isEmpty else {
            return [UInt8(ascii: "0")]
        }
        let scale = parts.exponent - parts.fractionDigits.count
        let magnitude: [UInt8]
        if scale >= 0 {
            guard significant.count + scale <= maximum.count else {
                throw .numberOutOfRange(number)
            }
            magnitude = significant + Array(repeating: UInt8(ascii: "0"), count: scale)
        } else {
            let dropped = -scale
            guard dropped <= significant.count, significant.suffix(dropped).allSatisfy({ $0 == UInt8(ascii: "0") }) else {
                throw .numberNotInteger(number)
            }
            magnitude = Array(significant.dropLast(dropped))
        }
        guard magnitude.count < maximum.count || (magnitude.count == maximum.count && !maximum.lexicographicallyPrecedes(magnitude)) else {
            throw .numberOutOfRange(number)
        }
        return switch parts.sign {
        case .negative: [UInt8(ascii: "-")] + magnitude
        case .nonNegative: magnitude
        }
    }
}

/// The pieces of a number's text.
private struct NumberParts {
    /// Whether the text starts with `-`.
    let sign: NumberSign
    /// Digits before the decimal point.
    let integerDigits: [UInt8]
    /// Digits after the decimal point.
    let fractionDigits: [UInt8]
    /// The exponent, clamped to ±100,000 (far beyond any integer canonical JSON can hold).
    let exponent: Int

    /// Splits validated number text.
    init(_ bytes: [UInt8]) {
        sign = bytes.first == UInt8(ascii: "-") ? .negative : .nonNegative
        let unsigned: [UInt8] =
            switch sign {
            case .negative: Array(bytes.dropFirst())
            case .nonNegative: bytes
            }
        let mantissaEnd = unsigned.firstIndex { $0 == UInt8(ascii: "e") || $0 == UInt8(ascii: "E") } ?? unsigned.endIndex
        let mantissa = unsigned[..<mantissaEnd]
        let point = mantissa.firstIndex(of: UInt8(ascii: ".")) ?? mantissa.endIndex
        integerDigits = Array(mantissa[..<point])
        fractionDigits = point < mantissa.endIndex ? Array(mantissa[(point + 1)...]) : []
        exponent = mantissaEnd < unsigned.endIndex ? Self.exponentValue(unsigned[(mantissaEnd + 1)...]) : 0
    }

    /// The clamped value of exponent text such as `+12` or `-3`.
    private static func exponentValue(_ text: ArraySlice<UInt8>) -> Int {
        let sign = text.first == UInt8(ascii: "-") ? -1 : 1
        let digits = text.drop { $0 == UInt8(ascii: "+") || $0 == UInt8(ascii: "-") }
        let magnitude = digits.reduce(0) { min($0 * 10 + Int($1 - UInt8(ascii: "0")), 100_000) }
        return sign * magnitude
    }
}

/// The sign of a number's text, kept apart from the digits so the canonical text can restore it.
private enum NumberSign {
    /// The text starts with `-`.
    case negative
    /// The text has no sign.
    case nonNegative
}
