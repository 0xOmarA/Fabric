/// A materialised JSON value with byte-exact keys and lossless numbers (backbone 8.1, 8.3).
///
/// Fabric builds its outgoing JSON from `JSONValue` and encodes it once (`encoded()`); retries resend
/// those bytes. Received documents stay as `JSONDocument` and are materialised only where a value must be
/// held or edited, such as the `extensions` of a content type, which keep unmodelled keys.
///
/// ```swift
/// let content: JSONValue = ["msgtype": "m.text", "body": "hello"]
/// let bytes = content.encoded()
/// ```
package enum JSONValue: Sendable, Hashable {
    /// `null`.
    case null
    /// `true` or `false`.
    case bool(Bool)
    /// A number, kept as text.
    case number(JSONNumber)
    /// A string.
    case string(String)
    /// An array.
    case array([JSONValue])
    /// An object with ordered, byte-exact keys.
    case object(JSONObject)

    /// Nesting allowed when materialising a value (8.1); the tape itself has no limit.
    package static let maximumDepth = 128

    /// Equality with byte-exact strings (Swift's `String` equality would merge canonical equivalents).
    package static func == (lhs: JSONValue, rhs: JSONValue) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null): true
        case (.bool(let left), .bool(let right)): left == right
        case (.number(let left), .number(let right)): left == right
        case (.string(let left), .string(let right)): left.utf8.elementsEqual(right.utf8)
        case (.array(let left), .array(let right)): left == right
        case (.object(let left), .object(let right)): left == right
        case (.null, _), (.bool, _), (.number, _), (.string, _), (.array, _), (.object, _): false
        }
    }

    /// Hashes consistently with `==`.
    package func hash(into hasher: inout Hasher) {
        switch self {
        case .null:
            hasher.combine(0)
        case .bool(let value):
            hasher.combine(1)
            hasher.combine(value)
        case .number(let value):
            hasher.combine(2)
            hasher.combine(value)
        case .string(let value):
            hasher.combine(3)
            hasher.combine(value)
        case .array(let values):
            hasher.combine(4)
            hasher.combine(values)
        case .object(let object):
            hasher.combine(5)
            hasher.combine(object)
        }
    }

    /// The compact UTF-8 encoding: no whitespace, keys in their order, numbers as received.
    package func encoded() -> [UInt8] {
        var output: [UInt8] = []
        JSONWriter.write(self, into: &output)
        return output
    }
}

/// Literal syntax for building outgoing JSON.
extension JSONValue: ExpressibleByNilLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByStringLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral
{
    /// `null`.
    package init(nilLiteral: ()) {
        self = .null
    }

    /// A boolean.
    package init(booleanLiteral value: Bool) {
        self = .bool(value)
    }

    /// An integer number.
    package init(integerLiteral value: Int64) {
        self = .number(JSONNumber(value))
    }

    /// A string.
    package init(stringLiteral value: String) {
        self = .string(value)
    }

    /// An array.
    package init(arrayLiteral elements: JSONValue...) {
        self = .array(elements)
    }

    /// An object whose keys keep the literal's order.
    package init(dictionaryLiteral elements: (JSONKey, JSONValue)...) {
        self = .object(JSONObject(members: elements.map { JSONObject.Member(key: $0.0, value: $0.1) }))
    }
}

/// The compact writer shared by `JSONValue.encoded()` and canonical JSON.
enum JSONWriter {
    /// Appends the compact encoding of `value`.
    static func write(_ value: JSONValue, into output: inout [UInt8]) {
        switch value {
        case .null:
            output.append(contentsOf: "null".utf8)
        case .bool(let flag):
            output.append(contentsOf: (flag ? "true" : "false").utf8)
        case .number(let number):
            output.append(contentsOf: number.text.utf8)
        case .string(let text):
            writeString(text.utf8, into: &output)
        case .array(let values):
            output.append(UInt8(ascii: "["))
            for (offset, element) in values.enumerated() {
                if offset > 0 {
                    output.append(UInt8(ascii: ","))
                }
                write(element, into: &output)
            }
            output.append(UInt8(ascii: "]"))
        case .object(let object):
            output.append(UInt8(ascii: "{"))
            for (offset, member) in object.members.enumerated() {
                if offset > 0 {
                    output.append(UInt8(ascii: ","))
                }
                writeString(member.key.rawValue.utf8, into: &output)
                output.append(UInt8(ascii: ":"))
                write(member.value, into: &output)
            }
            output.append(UInt8(ascii: "}"))
        }
    }

    /// Appends a quoted string with the minimal escapes of the canonical JSON grammar: `"` and `\`,
    /// the five short control escapes, `\u00XX` (lower-case hex) for the other control characters, and
    /// every other code point as raw UTF-8.
    static func writeString<Bytes: Sequence<UInt8>>(_ bytes: Bytes, into output: inout [UInt8]) {
        output.append(UInt8(ascii: "\""))
        for byte in bytes {
            switch byte {
            case UInt8(ascii: "\""): output.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "\"")])
            case UInt8(ascii: "\\"): output.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "\\")])
            case 0x08: output.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "b")])
            case 0x09: output.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "t")])
            case 0x0A: output.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "n")])
            case 0x0C: output.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "f")])
            case 0x0D: output.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "r")])
            case 0x00..<0x20:
                output.append(contentsOf: Array("\\u00".utf8))
                output.append(hexDigits[Int(byte >> 4)])
                output.append(hexDigits[Int(byte & 0x0F)])
            default:
                output.append(byte)
            }
        }
        output.append(UInt8(ascii: "\""))
    }

    /// Lower-case hexadecimal digits.
    private static let hexDigits = Array("0123456789abcdef".utf8)
}
