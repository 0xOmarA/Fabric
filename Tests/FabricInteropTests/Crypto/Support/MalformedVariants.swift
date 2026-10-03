/// Malformed relatives of a well-formed message or key, for accept/reject agreement checks (C65).
///
/// Each variant has a label so a disagreement names the exact input. The generic families (truncation,
/// bit flips, extension, version bytes) apply to any encoding; the structured families rebuild a
/// protobuf-style payload with reordered, repeated, unknown or oddly encoded fields, which a decoder
/// with different rules from vodozemac's would treat differently even where no MAC covers them.
struct MalformedVariant {
    /// What was done to the original.
    let label: String
    /// The resulting bytes.
    let bytes: [UInt8]
}

/// Builders of variant families.
enum MalformedVariants {
    /// Every proper prefix, every byte with its low and high bit flipped, the original with one and nine
    /// extra bytes, with a byte in front, and with the first byte replaced by each value in `versions`.
    static func generic(_ original: [UInt8], versions: [UInt8]) -> [MalformedVariant] {
        let truncations = (0..<original.count).map { MalformedVariant(label: "prefix \($0)", bytes: Array(original.prefix($0))) }
        let flips = original.indices.flatMap { position in
            [UInt8(0x01), 0x80].map { mask in
                MalformedVariant(
                    label: "flip \(mask) at \(position)",
                    bytes: original.enumerated().map { $0.offset == position ? $0.element ^ mask : $0.element })
            }
        }
        let extensions = [
            MalformedVariant(label: "one extra byte", bytes: original + [0]),
            MalformedVariant(label: "nine extra bytes", bytes: original + Array(repeating: 0xAB, count: 9)),
            MalformedVariant(label: "byte in front", bytes: [original.first ?? 0] + original),
        ]
        let versionSwaps = versions.map { version in
            MalformedVariant(label: "version \(version)", bytes: [version] + original.dropFirst())
        }
        return truncations + flips + extensions + versionSwaps
    }

    /// Structured rewrites of a version byte followed by a payload of length-delimited fields (`fields`
    /// in their original order): reordered, one field repeated, unknown fields of every wire type added,
    /// a length written as a non-minimal varint, a zero field number, wire types 6 and 7, a stray end-group
    /// marker, a skipped group, a varint longer than ten bytes and a field missing.
    static func structured(version: UInt8, fields: [Field]) -> [MalformedVariant] {
        let encode: ([Field]) -> [UInt8] = { list in [version] + list.flatMap(\.encoded) }
        let unknown: [(String, [UInt8])] = [
            ("unknown varint field", [0x28, 0x96, 0x01]), ("unknown length-delimited field", [0x32, 0x03, 0x61, 0x62, 0x63]),
            ("unknown fixed32 field", [0x3D, 1, 2, 3, 4]), ("unknown fixed64 field", [0x39, 1, 2, 3, 4, 5, 6, 7, 8]),
            ("skipped group", [0x43, 0x48, 0x01, 0x44]), ("zero field number", [0x02, 0x00]),
            ("wire type 6", [0x46, 0x00]), ("wire type 7", [0x47, 0x00]), ("stray end group", [0x44]),
            ("eleven-byte varint", [0x28] + Array(repeating: 0xFF, count: 10) + [0x01]),
            ("ten-byte varint ending in 2", [0x28] + Array(repeating: 0xFF, count: 9) + [0x02]),
            ("ten-byte varint ending in 1", [0x28] + Array(repeating: 0xFF, count: 9) + [0x01]),
            ("unterminated group", [0x43, 0x48, 0x01]), ("mismatched end group", [0x43, 0x4C]),
        ]
        let reordered = MalformedVariant(label: "fields reversed", bytes: encode(fields.reversed()))
        let repeated = fields.map { field in
            MalformedVariant(label: "field \(field.number) repeated", bytes: encode(fields + [field]))
        }
        let appended = unknown.map { MalformedVariant(label: "\($0.0) after", bytes: encode(fields) + $0.1) }
        let prepended = unknown.map { MalformedVariant(label: "\($0.0) before", bytes: [version] + $0.1 + fields.flatMap(\.encoded)) }
        let nonMinimal = fields.map { field in
            MalformedVariant(label: "field \(field.number) with a non-minimal length", bytes: encode(fields.map { $0.number == field.number ? $0.withPaddedLength : $0 }))
        }
        let missing = fields.map { field in
            MalformedVariant(label: "field \(field.number) missing", bytes: encode(fields.filter { $0.number != field.number }))
        }
        let wrongWireType = fields.map { field in
            MalformedVariant(
                label: "field \(field.number) as a varint first",
                bytes: [version] + [UInt8(field.number << 3)] + [0x01] + fields.flatMap(\.encoded))
        }
        return [reordered] + repeated + appended + prepended + nonMinimal + missing + wrongWireType
    }

    /// One length-delimited field of a payload.
    struct Field {
        /// The field number.
        let number: Int
        /// The value.
        let value: [UInt8]
        /// The length prefix as written; normally the minimal varint.
        let length: [UInt8]

        /// A field with a minimal length prefix.
        init(number: Int, value: [UInt8]) {
            self.init(number: number, value: value, length: Self.varint(value.count))
        }

        /// A field with a given length prefix.
        private init(number: Int, value: [UInt8], length: [UInt8]) {
            self.number = number
            self.value = value
            self.length = length
        }

        /// Key, length and value.
        var encoded: [UInt8] { [UInt8(number << 3 | 2)] + length + value }

        /// The same field with its length written in one byte more than needed.
        var withPaddedLength: Field {
            Field(number: number, value: value, length: Array(length.dropLast()) + [length.last.map { $0 | 0x80 } ?? 0x80, 0x00])
        }

        /// The minimal varint of `value`.
        private static func varint(_ value: Int) -> [UInt8] {
            let groups = sequence(first: value) { $0 >> 7 }.prefix { $0 != 0 }.map { UInt8($0 & 0x7F) }
            let digits = groups.isEmpty ? [UInt8(0)] : groups
            return digits.dropLast().map { $0 | 0x80 } + [digits.last ?? 0]
        }
    }
}
