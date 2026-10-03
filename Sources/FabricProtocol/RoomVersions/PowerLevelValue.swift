package import FabricJSON

/// Reading one power level value under a room version's value rule (spec `v1-stringy-power-levels`,
/// `v1-floaty-power-levels`, v10 integer-only power levels; DC 6.6).
extension PowerLevelValueRule {
    /// The largest magnitude a power level may have: the canonical JSON integer range, ±(2^53 − 1)
    /// (spec `m.room.power_levels`).
    package static let magnitudeLimit: Int64 = 9_007_199_254_740_991

    /// The level `view` denotes under this rule.
    ///
    /// Integers are accepted by every rule. Integer strings (optional surrounding whitespace, one optional
    /// `+` or `-`, decimal digits with any number of leading zeroes) are accepted up to version 9. Numbers
    /// with a fraction or exponent are accepted up to version 5 and truncated toward zero after applying
    /// the exponent. Every result must lie within `magnitudeLimit`.
    ///
    /// ```swift
    /// try PowerLevelValueRule.integersAndStrings.level(from: view)   // " +050 " -> 50
    /// ```
    package func level(from view: JSONView) throws(PowerLevelValueError) -> Int64 {
        switch view.kind {
        case .number:
            return try level(fromNumber: view)
        case .string:
            switch self {
            case .integersStringsAndFloats, .integersAndStrings:
                guard let text = try? view.string() else {
                    throw .wrongType(.string)
                }
                return try Self.level(fromIntegerString: text)
            case .integersOnly:
                throw .wrongType(.string)
            }
        case .null, .boolean, .array, .object:
            throw .wrongType(view.kind)
        }
    }

    /// A JSON number under this rule.
    private func level(fromNumber view: JSONView) throws(PowerLevelValueError) -> Int64 {
        guard let number = try? view.number() else {
            throw .wrongType(view.kind)
        }
        if let integer = try? number.int64() {
            return try Self.checked(integer, text: number.text)
        }
        switch self {
        case .integersStringsAndFloats:
            let value = number.double()
            guard value.isFinite else {
                throw .outOfRange(number.text)
            }
            let truncated = value.rounded(.towardZero)
            guard abs(truncated) <= Double(Self.magnitudeLimit) else {
                throw .outOfRange(number.text)
            }
            return Int64(truncated)
        case .integersAndStrings, .integersOnly:
            throw .notAnInteger(number.text)
        }
    }

    /// An integer string: whitespace, an optional sign, then decimal digits.
    private static func level(fromIntegerString text: String) throws(PowerLevelValueError) -> Int64 {
        let trimmed = text.trimmingWhitespace()
        let sign: Int64
        let digits: Substring
        switch trimmed.first {
        case "-":
            sign = -1
            digits = trimmed.dropFirst()
        case "+":
            sign = 1
            digits = trimmed.dropFirst()
        default:
            sign = 1
            digits = trimmed
        }
        guard !digits.isEmpty, digits.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }) else {
            throw .notAnInteger(text)
        }
        let significant = digits.drop { $0 == "0" }
        guard significant.utf8.count <= 16, let magnitude = Int64(significant.isEmpty ? "0" : String(significant)) else {
            throw .outOfRange(text)
        }
        return try checked(sign * magnitude, text: text)
    }

    /// `value` when it lies within `magnitudeLimit`.
    private static func checked(_ value: Int64, text: String) throws(PowerLevelValueError) -> Int64 {
        guard value >= -magnitudeLimit, value <= magnitudeLimit else {
            throw .outOfRange(text)
        }
        return value
    }
}

/// Whitespace trimming on both ends.
extension String {
    /// The text without leading and trailing whitespace (Unicode `White_Space`, the set Rust's `str::trim`
    /// removes, so integer strings read the way the reference server reads them).
    fileprivate func trimmingWhitespace() -> Substring {
        let start = firstIndex { !$0.isWhitespace } ?? endIndex
        let end = lastIndex { !$0.isWhitespace }.map(index(after:)) ?? start
        return self[start..<max(start, end)]
    }
}

/// Why one power level value was refused.
package enum PowerLevelValueError: Error, Sendable, Equatable {
    /// The value has a JSON type the version's rule does not accept.
    case wrongType(JSONKind)
    /// A number or string that is not an integer under the version's rule.
    case notAnInteger(String)
    /// An integer outside ±(2^53 − 1).
    case outOfRange(String)
}
