/// A JSON number kept as its exact text, so nothing is lost to binary floating point (backbone 8.1).
///
/// Received numbers re-encode byte-for-byte; numbers Fabric creates come from integers. Conversions are
/// explicit and typed: `int64()` refuses fractions, exponents and out-of-range values rather than
/// rounding, and canonical JSON applies its own integer rule (`CanonicalJSON`).
package struct JSONNumber: Sendable, Hashable {
    /// The number's text in RFC 8259 grammar.
    package let text: String

    /// A number from text, validated against the grammar.
    package init(_ text: String) throws(JSONDecodingError) {
        guard JSONNumberGrammar.matches(Array(text.utf8)) else {
            throw JSONDecodingError(.invalidNumber)
        }
        self.text = text
    }

    /// A number from text the tokenizer already validated.
    init(validatedText: String) {
        text = validatedText
    }

    /// An integer number.
    package init(_ value: Int64) {
        text = String(value)
    }

    /// An integer number.
    package init(_ value: Int) {
        text = String(value)
    }

    /// Byte equality of the texts: `1` and `1.0` are different numbers on the wire.
    package static func == (lhs: JSONNumber, rhs: JSONNumber) -> Bool {
        lhs.text.utf8.elementsEqual(rhs.text.utf8)
    }

    /// Hashes the text.
    package func hash(into hasher: inout Hasher) {
        hasher.combine(text)
    }

    /// The value as a 64-bit integer; only integer grammar (no fraction, no exponent) within range.
    package func int64() throws(JSONDecodingError) -> Int64 {
        guard !text.utf8.contains(where: { $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "e") || $0 == UInt8(ascii: "E") }),
            let value = Int64(text)
        else {
            throw JSONDecodingError(.numberOutOfRange(text))
        }
        return value
    }

    /// The nearest double; huge magnitudes become infinite, as in every IEEE reader.
    package func double() -> Double {
        Double(text) ?? .nan
    }
}

/// The RFC 8259 number grammar over bytes.
enum JSONNumberGrammar {
    /// Whether `bytes` is exactly one number.
    static func matches(_ bytes: [UInt8]) -> Bool {
        var tokenizer = JSONTokenizer(cursor: ByteCursor(bytes: bytes))
        guard case .some(.number) = try? tokenizer.next(), case .some(.end) = try? tokenizer.next() else {
            return false
        }
        return true
    }
}
